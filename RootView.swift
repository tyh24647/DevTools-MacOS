import SwiftUI
import Combine

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var updater: PackageUpdater
    @StateObject private var media: MediaLibrary
    @StateObject private var plugins: PluginLibrary
    @StateObject private var browser: BrowserController
    @StateObject private var pluginTest = PluginTestSession()
    @State private var selection = 0
    @State private var downloadsPath: [String] = []
    @AppStorage(OnboardingView.completionKey) private var hasCompletedOnboarding = false
    @State private var showsOnboarding = false

    init() {
        let media = MediaLibrary()
        let plugins = PluginLibrary()
        _media = StateObject(wrappedValue: media)
        _plugins = StateObject(wrappedValue: plugins)
        _browser = StateObject(wrappedValue: BrowserController(media: media, plugins: plugins))
    }

    var body: some View {
        TabView(selection: $selection) {
            browserTab
            #if DEVTOOLS_INTERNAL_FEATURES
            downloadsTab
            #endif
            pluginsTab
            safariListsTab
            toolsTab
            settingsTab
        }
        #if targetEnvironment(macCatalyst)
        .focusedSceneValue(\.devToolsBrowser, browser)
        #endif
        .safeAreaInset(edge: .top, spacing: 0) { PluginTestBanner() }
        .sheet(isPresented: $pluginTest.previewOpen) { PluginTestPreview().environmentObject(pluginTest).environmentObject(plugins) }
        .environmentObject(pluginTest)
        .environmentObject(media)
        .environmentObject(plugins)
        .environmentObject(browser)
        .task {
            #if DEVTOOLS_INTERNAL_FEATURES
            media.onPreviewRestore = { selection = 1 }
            #endif
            browser.configure(model)
            showsOnboarding = !hasCompletedOnboarding
        }
        .fullScreenCover(isPresented: $showsOnboarding) {
            OnboardingView()
        }
        .onChange(of: model.config.revision) { _, _ in browser.configure(model) }
        .onChange(of: updater.isChecking) { _, checking in
            if !checking { browser.refreshTools() }
        }
        .onChange(of: plugins.rows) { _, _ in browser.reloadPageTools() }
        .onOpenURL { url in
            #if DEVTOOLS_INTERNAL_FEATURES
            selection = ["download", "open-download", "stop-download"].contains(url.host ?? "") ? 1 : 0
            browser.handle(url)
            if url.host == "open-download", let file = media.requestedPreview {
                let root = media.root.standardizedFileURL.resolvingSymlinksInPath().path
                let folders = file.path.dropFirst(root.count + 1).split(separator: "/").dropLast()
                var path: [String] = []
                for folder in folders {
                    path.append(path.last.map { $0 + "/" + folder } ?? String(folder))
                }
                downloadsPath = path
            }
            #else
            if let source = PageToolImport.sourceURL(from: url) {
                selection = 2
                plugins.pendingImportURL = source
            } else if url.scheme == "devtools", url.host == "browse" {
                selection = 0
                browser.handle(url)
            }
            #endif
        }
#if DEVTOOLS_INTERNAL_FEATURES
        .sheet(item: Binding(get: {
            ReleaseFeatures.experimentalTools ? media.pending : nil
        }, set: { media.pending = $0 })) { source in
            SaveMediaView(source: source)
                .environmentObject(media)
                .environmentObject(browser)
                .presentationDetents([.medium, .large])
        }
#endif
        .alert("DevTools", isPresented: Binding(get: {
            media.notice != nil || browser.notice != nil
        }, set: { shown in
            if !shown { media.notice = nil; browser.notice = nil }
        })) {
            Button(role: .cancel) {
                media.notice = nil
                browser.notice = nil
            } label: {
                Text("OK")
            }
        } message: { Text(media.notice ?? browser.notice ?? "") }
    }

    private var browserTab: some View {
        BrowserView()
        .tabItem {
            Label("Browser", systemImage: "safari")
        }
        .tag(0)
    }

    #if DEVTOOLS_INTERNAL_FEATURES
    private var downloadsTab: some View {
        NavigationStack(path: $downloadsPath) {
            DownloadsView()
                .navigationDestination(for: String.self) { relative in
                    DownloadsView(relative: relative)
                }
        }
        .tabItem {
            Label("Downloads", systemImage: "arrow.down.circle")
        }
        .tag(1)
    }

    #endif

    private var pluginsTab: some View {
        NavigationStack {
            PluginsView()
        }
        .tabItem {
            Label("Plugins", systemImage: "puzzlepiece.extension")
        }
        .tag(2)
    }

    private var safariListsTab: some View {
        NavigationStack {
            ListsView()
        }
        .tabItem {
            Label("Lists", systemImage: "list.bullet.rectangle")
        }
        .tag(5)
    }

    private var toolsTab: some View {
        NavigationStack {
            ToolsView()
        }
        .tabItem {
            Label("Tools", systemImage: "wrench.and.screwdriver")
        }
        .tag(3)
    }

    private var settingsTab: some View {
        NavigationStack {
            SettingsView()
        }
        .tabItem {
            Label("Settings", systemImage: "gearshape")
        }
        .tag(4)
    }
}

/// Sections shared by the single Settings form; owns no navigation container.
struct SettingsOverviewSections: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        Image("BrandIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("⚙︎ DevTools")
                                .font(.largeTitle.bold())
                                .minimumScaleFactor(0.75)
                            Text("Your web console. Everywhere you need it.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Pill(text: model.isPro ? "Pro unlocked" : "Free edition", symbol: model.isPro ? "sparkles" : "terminal")
                        Pill(text: "Safari extension", symbol: "safari")
                    }
                    Text(model.config.enabled ? "Ready to run on matching pages once Safari permission is granted." : "Automatic injection is paused. Existing visible tabs update within a few seconds.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
            Section {
                Toggle("Run on every webpage", isOn: model.binding(\.runEverywhere))
                HStack {
                    Label("Active AllowLists", systemImage: "checkmark.shield")
                    Spacer()
                    Text("\(model.config.lists.filter { $0.selected && $0.kind == .allow }.count)")
                        .monospacedDigit()
                }
                HStack {
                    Label("Active blacklists", systemImage: "hand.raised")
                    Spacer()
                    Text("\(model.config.lists.filter { $0.selected && $0.kind == .block }.count)")
                        .monospacedDigit()
                }
            } header: {
                Text("Page access")
            } footer: {
                Text(model.config.runEverywhere ? "Runs on permitted HTTP and HTTPS pages except matches in your selected blacklists." : "Runs only on pages matching a selected AllowList. Blacklists still take priority. An empty selection allows no pages.")
            }
        }
    }
}

struct SetupView: View {
    var body: some View {
        List {
            Section("Safari permission") {
                Label("Open Settings → Apps → Safari → Extensions.", systemImage: "1.circle.fill")
                Label("Choose ⚙︎ DevTools and turn on Allow Extension.", systemImage: "2.circle.fill")
                Label("Grant website access, including All Websites if you want automatic injection everywhere.", systemImage: "3.circle.fill")
                Label("Reload a page. Tap the floating console button or open Safari’s extension menu.", systemImage: "4.circle.fill")
            }
            Section("Share sheet actions") {
                Text("In Safari, tap Share and scroll to the actions. Use Edit Actions to add the six DevTools actions to Favorites. iOS controls their ordering and may truncate long names.")
                Text("Show opens the current page’s console. Hide hides its panel and floating button. Enable and Disable change the global DevTools switch. Show still respects your lists and Safari permissions.")
                Text("Add to AllowList and Add to Blacklist let you choose a list and match type before saving. Changes apply to Safari as soon as the action closes.")
            }
            Section("What to expect") {
                Text("Safari cannot inject into its own settings pages, reader internals or protected browser pages. Permission can also be limited by website or Safari profile.")
                Text("The extension starts as early as Safari allows. Requests or logs created before it starts may not be captured. The resource waterfall also reads buffered Performance entries.")
                Text("Vue tools work best on development builds with DevTools hooks available. Some production apps remove those hooks; no extension can guarantee inspecting every Vue app.")
            }
        }
        .navigationTitle("Safari setup")
    }
}

struct RulesHelpView: View {
    var body: some View {
        List {
            Section("Priority") {
                Text("1. Disabled means do not run.\n2. A match in any selected blacklist means do not run.\n3. Run on every webpage allows remaining pages.\n4. Otherwise, a selected AllowList must match.")
            }
            Section("Examples") {
                LabeledContent("Domain & subdomains", value: "example.com")
                Text("Matches example.com and api.example.com, but never notexample.com.")
                LabeledContent("Exact URL", value: "https://example.com/debug")
                Text("Matches the full URL including its query string. Fragments are ignored.")
                LabeledContent("Wildcard", value: "*://*.example.com/*")
                Text("* matches any sequence; ? matches one character. A wildcard is anchored to the entire URL and is case sensitive. *.example.com does not include the bare example.com host.")
                LabeledContent("Regular expression", value: #"/^https:\/\/example\.com\/debug/i"#)
                Text("Use JavaScript regex syntax with optional /pattern/imu flags. Matching uses the normalized URL without its fragment. Patterns are limited to 512 characters, URLs to 4096. Backreferences, lookarounds, repeated complex groups and more than four variable-length repetitions are rejected.")
            }
            Section("Lists") {
                Text("Select several lists to combine them. Unselected lists do not affect matching. An invalid active rule stops injection and is reported in the Safari popup.")
            }
        }
        .textSelection(.enabled)
        .navigationTitle("Matching guide")
    }
}
