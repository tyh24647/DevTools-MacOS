import SwiftUI

@main
struct DevToolsApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var purchases = PurchaseStore()
    @StateObject private var updater = PackageUpdater()
    @Environment(\.scenePhase) private var scenePhase

    #if targetEnvironment(macCatalyst)
    @FocusedValue(\.devToolsBrowser) private var focusedBrowser
    #endif

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(purchases)
                .environmentObject(updater)
                .tint(model.accent)
                .preferredColorScheme(model.colorScheme)
                .task {
                    purchases.onChange = {
                        model.reload()
                    }
                    await purchases.load()
                    await updater.check(enabled: model.config.automaticallyInstallUpdates)
                }
                .onChange(of: scenePhase) { oldPhase, newPhase in
                    if newPhase == .active {
                        model.reload()
                        Task {
                            await purchases.refreshEntitlements()
                            await updater.check(enabled: model.config.automaticallyInstallUpdates)
                        }
                    }
                }
                .alert("DevTools", isPresented: Binding(get: {
                    model.error != nil
                }, set: { shown in
                    if !shown {
                        model.error = nil
                    }
                })) {
                    Button("OK", role: .cancel) {
                        model.error = nil
                    }
                } message: {
                    Text(model.error ?? "")
                }
        }
        #if targetEnvironment(macCatalyst)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Browser Tab") { _ = focusedBrowser?.newTab() }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(focusedBrowser == nil || (focusedBrowser?.tabs.count ?? 12) >= 12)
                Button("Close Browser Tab") {
                    if let browser = focusedBrowser, let tab = browser.current { browser.close(tab) }
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(focusedBrowser?.current == nil)
            }
            CommandMenu("Browser") {
                Button("Reload Page") { focusedBrowser?.current?.reloadAfterTermination() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(focusedBrowser?.current?.webView.url == nil)
                Button("Back") { focusedBrowser?.current?.webView.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(focusedBrowser?.current?.canBack != true)
                Button("Forward") { focusedBrowser?.current?.webView.goForward() }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(focusedBrowser?.current?.canForward != true)
            }
        }
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private struct DevToolsBrowserFocusKey: FocusedValueKey {
    typealias Value = BrowserController
}

extension FocusedValues {
    var devToolsBrowser: BrowserController? {
        get { self[DevToolsBrowserFocusKey.self] }
        set { self[DevToolsBrowserFocusKey.self] = newValue }
    }
}
#endif

