#if DEVTOOLS_INTERNAL_FEATURES
import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct PluginsView: View {
    @EnvironmentObject private var library: PluginLibrary
    @EnvironmentObject private var testSession: PluginTestSession
    @EnvironmentObject private var browser: BrowserController
    @State private var editing: UserPlugin?
    @State private var importing = false
    @State private var importURL = ""
    @State private var urlSheet = false

    var body: some View {
        List {
            PluginGenerationLinks()
            Section {
                Text("Custom Eruda panels and userscripts run only on matching pages in the in-app browser. Edited/imported scripts stay disabled until you enable them.")
                    .font(.caption)
            }
            ForEach(Dictionary(grouping: library.rows, by: \.folder).keys.sorted(), id: \.self) { folder in
                Section(folder.isEmpty ? "Scripts" : folder) {
                    ForEach(library.rows.filter { $0.folder == folder }) { row in
                        VStack(alignment: .leading) {
                            Toggle(isOn: Binding(get: { row.enabled }, set: { value in
                                do {
                                    try library.enable(row.id, value: value)
                                    browser.refreshTools()
                                } catch {
                                    library.error = error.localizedDescription
                                }
                            })) {
                                VStack(alignment: .leading) {
                                    Text(row.name)
                                    Text("\(row.kind) · \(row.tags)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack {
                                Button("Edit") {
                                    editing = row
                                }
                                ShareLink(item: row.source, subject: Text(row.name), preview: SharePreview(row.name))
                                Spacer()
                                Button("Delete", role: .destructive) {
                                    do {
                                        try library.delete(row.id)
                                        browser.refreshTools()
                                    } catch {
                                        library.error = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .navigationTitle("Plugins & scripts")
        .toolbar {
            Menu {
                Button("New userscript") {
                    editing = UserPlugin(name: "New userscript", kind: "userscript", source: "// ==UserScript==\n// @name New userscript\n// @match https://example.com/*\n// @grant none\n// @run-at document-end\n// ==/UserScript==\n\n(() => {\n    console.log('DevTools userscript');\n})();\n")
                }
                Button("New Eruda panel") {
                    editing = UserPlugin(name: "My panel", kind: "eruda", source: "module.exports = {\n    name: 'My panel',\n    init($el) {\n        $el.text('Hello from DevTools');\n    }\n};\n")
                }
                Button("Import local JavaScript") {
                    importing = true
                }
                Button("Import JavaScript URL") {
                    urlSheet = true
                }
            } label: {
                Image(systemName: "plus")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.javaScript, .plainText]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer {
                    if access {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                guard ((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0) <= 256 * 1024 else {
                    throw MediaFailure.invalid("Script exceeds 256 KB.")
                }
                let source = try String(contentsOf: url, encoding: .utf8)
                editing = UserPlugin(name: url.deletingPathExtension().lastPathComponent,
                                     kind: source.contains("==UserScript==") ? "userscript" : "eruda", source: source)
            } catch {
                library.error = error.localizedDescription
            }
        }
        .alert("Import JavaScript", isPresented: $urlSheet) {
            TextField("https://example.com/script.js", text: $importURL)
            Button("Read for review") {
                Task {
                    do {
                        guard let url = BrowserController.normalizedURL(importURL) else {
                            throw MediaFailure.invalid("Enter an HTTP(S) JavaScript URL.")
                        }
                        let http = MediaHTTP(page: url, cookies: [], limit: 256 * 1024)
                        defer { http.close() }
                        let data = try await http.data(url, maximum: 256 * 1024).0
                        guard let source = String(data: data, encoding: .utf8) else {
                            throw MediaFailure.invalid("Script is not UTF-8 text.")
                        }
                        editing = UserPlugin(name: url.lastPathComponent, kind: source.contains("==UserScript==") ? "userscript" : "eruda", source: source)
                    } catch {
                        library.error = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editing) { row in
            PluginEditor(row: row)
        }
        .alert("Scripts", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") {
                library.error = nil
            }
        } message: {
            Text(library.error ?? "")
        }
    }
}

struct PluginEditor: View {
    @EnvironmentObject private var library: PluginLibrary
    @EnvironmentObject private var testSession: PluginTestSession
    @EnvironmentObject private var browser: BrowserController
    @Environment(\.dismiss) private var dismiss
    @State var row: UserPlugin
    @State private var options: [String: Any] = UserDefaults.standard.dictionary(forKey: "editor-options-v2") ?? ["theme": "dark", "matchBrackets": true, "closeBrackets": true, "wrap": true, "indentSize": 4]
    @State private var optionsSheet = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack {
                TextField("Script name", text: $row.name)
                    .textFieldStyle(.roundedBorder)
                Picker("Kind", selection: $row.kind) {
                    Text("Userscript").tag("userscript")
                    Text("Eruda panel").tag("eruda")
                }
                .pickerStyle(.segmented)
                HStack {
                    TextField("Folder / subfolder", text: $row.folder)
                    TextField("Tags", text: $row.tags)
                }
                .textFieldStyle(.roundedBorder)
                CodeEditor(source: $row.source, error: $error, kind: row.kind, options: options)
                    .frame(minHeight: 300)
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding()
            .safeAreaInset(edge: .top, spacing: 0) { PluginTestBanner() }
            .navigationTitle("Edit script")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        optionsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(testSession.testingEnabled && !UserDefaults.standard.bool(forKey: "plugins.directImport") ? "Test draft" : "Save") {
                        do {
                            if testSession.testingEnabled && !UserDefaults.standard.bool(forKey: "plugins.directImport") { try testSession.begin(row, library: library) }
                            else { try library.save(row); browser.refreshTools() }
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .disabled(row.source.utf8.count > 256 * 1024 || row.name.isEmpty)
                }
            }
            .sheet(isPresented: $optionsSheet) {
                NavigationStack {
                    Form {
                        Picker("Theme", selection: option("theme", fallback: "dark")) {
                            Text("Dark").tag("dark")
                            Text("Light").tag("light")
                        }
                        ForEach(["invisibles", "matchBrackets", "closeBrackets", "wrap", "singleQuote", "semicolons"], id: \.self) { key in
                            Toggle(key, isOn: option(key, fallback: key == "wrap" || key == "matchBrackets" || key == "closeBrackets"))
                        }
                        Picker("Indentation", selection: option("indent", fallback: "spaces")) {
                            Text("Spaces").tag("spaces")
                            Text("Tabs").tag("tabs")
                        }
                        Stepper("Indent size: \(options["indentSize"] as? Int ?? 4)", value: option("indentSize", fallback: 4), in: 2...8)
                        Stepper("Font size: \(options["fontSize"] as? Int ?? 14)", value: option("fontSize", fallback: 14), in: 12...24)
                    }
                    .navigationTitle("Editor settings")
                    .toolbar {
                        Button("Done") {
                            UserDefaults.standard.set(options, forKey: "editor-options-v2")
                            optionsSheet = false
                        }
                    }
                }
            }
        }
    }

    private func option<Value>(_ name: String, fallback: Value) -> Binding<Value> {
        Binding(get: { options[name] as? Value ?? fallback }, set: { options[name] = $0 })
    }
}

struct CodeEditor: UIViewRepresentable {
    @Binding var source: String
    @Binding var error: String?
    var kind: String
    var options: [String: Any]

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "editorBridge")
        configuration.userContentController.addUserScript(WKUserScript(source: "globalThis.editorBridge={postMessage:(value)=>webkit.messageHandlers.editorBridge.postMessage(value)}", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.view = view
        let file = Bundle.main.url(forResource: "BrowserResources", withExtension: nil)!.appendingPathComponent("editor/index.html")
        var html = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        html = html.replacingOccurrences(of: "<head>", with: "<head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data:\">")
        view.loadHTMLString(html, baseURL: URL(string: "https://editor.devtools.invalid/"))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.owner = self
        let encoded = PluginLibrary.json(options)
        if context.coordinator.loaded && encoded != context.coordinator.options {
            context.coordinator.initialize()
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "editorBridge")
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var owner: CodeEditor
        weak var view: WKWebView?
        var loaded = false
        var options = ""
        init(_ owner: CodeEditor) {
            self.owner = owner
        }
        func initialize() {
            options = PluginLibrary.json(owner.options)
            view?.evaluateJavaScript("DevToolsEditor.init(\(PluginLibrary.json(owner.source)),\(PluginLibrary.json(owner.kind)),\(options))")
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            initialize()
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(["about:blank", "https://editor.devtools.invalid/"].contains(navigationAction.request.url?.absoluteString ?? "") ? .allow : .cancel)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let raw = message.body as? String, raw.utf8.count <= 1_600_000,
                  let data = raw.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let value = object["source"] as? String else {
                return
            }
            owner.source = value
            owner.error = object["error"] as? String
        }
    }
}

#else
import SwiftUI
import UniformTypeIdentifiers

struct PluginsView: View {
    @EnvironmentObject private var library: PluginLibrary
    @EnvironmentObject private var testSession: PluginTestSession
    @State private var editing: UserPlugin?
    @State private var approving: UserPlugin?
    @State private var importing = false
    @State private var importURL = ""
    @State private var urlSheet = false
    @State private var loading = false

    var body: some View {
        List {
            PluginGenerationLinks()
            Section {
                Text("Customize pages in the in-app browser with JavaScript or CSS. Each script requires approval for one exact HTTPS website. Scripts can read and change that website’s page content; only enable source you trust.")
                Text("Scripts have no native app APIs. GM APIs, remote dependencies and automatic updates are unsupported. Saving source or permissions disables the script. Changes reload open browser pages.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Native browser allow/block rules also apply. Active regex rules pause page tools.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Imported plugins are unsigned and unverified. DevTools is not responsible for unusual behavior caused by third-party plugins. Only enable code you understand and trust; it may read page content and signed-in information.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Disable all plugins", role: .destructive) {
                    perform { try library.disableAll() }
                }
            }
            ForEach(library.rows) { row in
                Section {
                    Toggle(isOn: Binding(get: { row.enabled }, set: { value in
                        if value { approving = row }
                        else { perform { try library.enable(row.id, value: false) } }
                    })) {
                        VStack(alignment: .leading) {
                            Text(row.name)
                            Text(row.website ?? "Website required").font(.caption)
                        }
                    }
                    Button("Review source and website") { editing = row }
                    Button("Delete", role: .destructive) { perform { try library.delete(row.id) } }
                }
            }
            if loading { ProgressView("Reading source…") }
        }
        .navigationTitle("Plugins")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("New JavaScript / paste source") { editing = draft(kind: "userscript") }
                Button("New CSS / paste source") { editing = draft(kind: "css") }
                Button("Import from Files") { importing = true }
                Button("Import HTTPS URL") { urlSheet = true }
            } label: { Label("Add plugin", systemImage: "plus") }
            .disabled(loading)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.javaScript, .css, .plainText]) { result in
            perform {
                let url = try result.get()
                let source = try PageToolImport.readSourceFile(url)
                editing = UserPlugin(name: url.deletingPathExtension().lastPathComponent,
                                     kind: url.pathExtension.lowercased() == "css" ? "css" : "userscript", source: source)
            }
        }
        .alert("Review external plugin source", isPresented: $urlSheet) {
            TextField("https://example.com/tool.user.js", text: $importURL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Read source") {
                loading = true
                Task { @MainActor in
                    defer { loading = false }
                    do {
                        let source = try await PageToolImport().read(importURL)
                        editing = UserPlugin(name: "Imported page tool", kind: URL(string: importURL)?.pathExtension.lowercased() == "css" ? "css" : "userscript", source: source)
                    } catch { library.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This is unsigned code from an unverified developer. Reading source does not install or run it. Review the code, choose its website permission, and enable it only if you accept the risks.")
        }
        .onAppear(perform: consumePendingImport)
        .onChange(of: library.pendingImportURL) { _, _ in consumePendingImport() }
        .onChange(of: loading) { _, _ in consumePendingImport() }
        .onChange(of: urlSheet) { _, _ in consumePendingImport() }
        .onChange(of: importing) { _, _ in consumePendingImport() }
        .sheet(item: $editing, onDismiss: consumePendingImport) { row in PluginEditor(row: row) }
        .sheet(item: $approving, onDismiss: consumePendingImport) { row in
            NavigationStack {
                List {
                    Section("Website permission") {
                        Text(row.website ?? "")
                        Text("Allow this script to read and change pages on this exact website, including signed-in pages. Subdomains and other ports are excluded.")
                    }
                    Section("Source to enable") {
                        Text(row.source).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    Button("Allow and enable") {
                        perform { try library.enable(row.id, value: true) }
                        approving = nil
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) { PluginTestBanner() }
                .navigationTitle(row.name)
                .toolbar { Button("Cancel") { approving = nil } }
            }
        }
        .alert("Plugins", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }

    private func consumePendingImport() {
        guard editing == nil, approving == nil, !loading, !importing, !urlSheet,
              let source = library.pendingImportURL else { return }
        importURL = source
        library.pendingImportURL = nil
        urlSheet = true
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { library.error = error.localizedDescription }
    }
    private func draft(kind: String) -> UserPlugin {
        UserPlugin(name: kind == "css" ? "Page outline" : "Page inspection", kind: kind,
                   source: kind == "css" ? "/* Highlight page structure */\nmain, article, nav { outline: 2px solid #7155dc; }" : "// ==UserScript==\n// @name Page inspection\n// @grant none\n// @run-at document-end\n// ==/UserScript==\nconsole.log('Page title:', document.title);", website: "https://example.com")
    }
}

struct PluginEditor: View {
    @EnvironmentObject private var library: PluginLibrary
    @EnvironmentObject private var testSession: PluginTestSession
    @Environment(\.dismiss) private var dismiss
    @State var row: UserPlugin
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                PluginGenerationLinks(styleOnly: row.kind == "css")
                Section("Page tool") {
                    TextField("Name", text: $row.name)
                    Picker("Source type", selection: $row.kind) {
                        Text("JavaScript").tag("userscript")
                        Text("CSS").tag("css")
                    }
                    TextField("https://example.com", text: Binding(get: { row.website ?? "" }, set: { row.website = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Text("Permission covers this exact HTTPS origin (scheme, host and port), on all paths. Source metadata cannot expand it. Saving always disables the script until you approve it again.").font(.caption)
                }
                Section("Review / paste source") {
                    TextEditor(text: $row.source)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .frame(minHeight: 300)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .safeAreaInset(edge: .top, spacing: 0) { PluginTestBanner() }
            .navigationTitle("Edit page tool")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(testSession.testingEnabled && !UserDefaults.standard.bool(forKey: "plugins.directImport") ? "Test draft" : "Save disabled") {
                        do {
                            if testSession.testingEnabled && !UserDefaults.standard.bool(forKey: "plugins.directImport") { try testSession.begin(row, library: library) }
                            else { try library.save(row) }
                            dismiss()
                        }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}
#endif

// Shared generation and draft testing UI. Candidates live only in memory until Save.
import SwiftUI
import WebKit
import Combine

@MainActor
final class PluginTestSession: ObservableObject {
    @Published var candidate: UserPlugin?
    @Published var previewOpen = false
    @Published var ran = false
    @Published var confirmed = false
    @Published var message = "Run the sample preview, then check the behavior before saving."
    var testingEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "plugins.testingEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "plugins.testingEnabled"); if !newValue { UserDefaults.standard.set(false, forKey: "plugins.directImport"); cancel() } }
    }
    func begin(_ draft: UserPlugin, library: PluginLibrary) throws {
        guard candidate == nil else { throw NSError(domain: "PluginTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Save or cancel the current test first."]) }
        var row = draft
        #if !DEVTOOLS_INTERNAL_FEATURES
        row.website = PluginLibrary.origin(row.website ?? "")
        #endif
        try library.validate(row)
        row.enabled = false
        candidate = row; ran = false; confirmed = false; previewOpen = false
        message = "Tap the red Plugin test mode bar to open the sample preview. Real websites can differ."
    }
    func cancel() { candidate = nil; previewOpen = false; ran = false; confirmed = false }
    func save(library: PluginLibrary) {
        guard let candidate, ran, confirmed else { return }
        do { try library.save(candidate); cancel() }
        catch { message = error.localizedDescription }
    }
}

struct PluginTestBanner: View {
    @EnvironmentObject private var session: PluginTestSession
    @EnvironmentObject private var library: PluginLibrary
    var body: some View {
        if session.candidate != nil {
            HStack {
                Button("Plugin test mode") { session.previewOpen = true }.font(.subheadline.bold())
                Spacer()
                Button { session.save(library: library) } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel("Save tested draft disabled").disabled(!session.ran || !session.confirmed)
                Button { session.cancel() } label: { Image(systemName: "xmark") }.accessibilityLabel("Cancel plugin test")
            }
            .padding(.horizontal).frame(minHeight: 48).foregroundStyle(.white).tint(.white).background(Color(red: 0.65, green: 0.04, blue: 0.09))
        }
    }
}

struct PluginTestingSettings: View {
    @EnvironmentObject private var session: PluginTestSession
    @AppStorage("plugins.testingEnabled") private var testing = false
    @AppStorage("plugins.directImport") private var direct = false
    var body: some View {
        Section("Plugin testing") {
            Toggle("Enable plugin testing", isOn: $testing)
                .onChange(of: testing) { _, value in session.testingEnabled = value }
            Toggle("Allow import without testing first", isOn: $direct).disabled(!testing)
            Text("Testing uses a fresh sample page without your browser cookies. Save keeps source disabled until you approve it. Skipping testing does not auto-enable scripts.").font(.caption)
        }
    }
}

struct PluginGenerationLinks: View {
    var styleOnly = false
    var body: some View {
        Section("AI generation") {
            if !styleOnly {
                NavigationLink { PluginGenerationService(service: "plugin") } label: { Label("Describe a Plugin...", systemImage: "sparkles") }
                NavigationLink { PluginGenerationService(service: "extension") } label: { Label("Describe an Extension...", systemImage: "sparkles") }
            }
            NavigationLink { PluginGenerationService(service: "style") } label: { Label("Describe a custom style...", systemImage: "sparkles") }
        }
    }
}

struct PluginGenerationService: View {
    let service: String
    @State private var help = false
    private var title: String { service == "style" ? "Custom style" : service.capitalized }
    var body: some View {
        List {
            Section {
                Text(service == "style" ? "Describe colors, spacing, typography, or page elements to change. Generate CSS for one website." : service == "extension" ? "Describe a website enhancement. Generate a page-scoped userscript; native Safari extensions require a separate compiled app." : "Describe a page tool or automation. Generate self-contained JavaScript for one approved website.")
                Button("How AI generation works") { help = true }
                Link(destination: URL(string: "https://tylero056.com/devtools/generate/?service=\(service)&platform=ios")!) {
                    Label(service == "style" ? "Describe a custom style..." : service == "extension" ? "Describe an Extension..." : "Describe a Plugin...", systemImage: "sparkles")
                }
                Text("The site creates a draft for review. Download the source and import it into Plugins. Test it before enabling it.").font(.caption)
            }
        }
        .navigationTitle(title + " generation")
        .sheet(isPresented: $help) {
            NavigationStack {
                List {
                    Text("Your description and chosen website are sent to the hosted generator. It drafts \(service == "style" ? "CSS" : "JavaScript") and performs a second model review for compatibility. It does not receive your browsing cookies or execute code in your signed-in pages. AI review can miss problems.")
                    Text("Review the source, import it into DevTools, and use plugin test mode on the sample page. Check the actual target website separately. Save stores source disabled; enabling remains a separate decision.")
                    Link("Details and troubleshooting FAQ", destination: URL(string: "https://tylero056.com/devtools/generate/help/#\(service)")!)
                }.navigationTitle("How it works").toolbar { Button("Done") { help = false } }
            }
        }
    }
}

struct PluginTestPreview: View {
    @EnvironmentObject private var session: PluginTestSession
    @EnvironmentObject private var library: PluginLibrary
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PluginTestBanner()
                Text(session.message).font(.caption).padding()
                if let row = session.candidate {
                    PluginSampleWebView(row: row, session: session).id(row.id)
                }
                Toggle("I checked the expected behavior on this sample", isOn: $session.confirmed)
                    .disabled(!session.ran).padding()
            }
            .navigationTitle("Isolated plugin preview").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Keep testing later") { session.previewOpen = false } }
        }
    }
}

private struct PluginSampleWebView: UIViewRepresentable {
    let row: UserPlugin
    let session: PluginTestSession
    func makeCoordinator() -> Coordinator { Coordinator(session) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "testResult")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        let source = PluginLibrary.json(row.source)
        let action: String
        if row.kind == "css" {
            action = "const s=document.createElement('style');s.textContent=\(source);document.head.append(s);"
        } else if row.kind == "eruda" {
            let bundleURL = Bundle.main.url(forResource: "BrowserResources", withExtension: nil)?.appendingPathComponent("vendor/eruda.js")
            let eruda = bundleURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            action = "(0,eval)(\(PluginLibrary.json(eruda)));eruda.init();const module={exports:{}};let tool=new Function('module','exports',\(source))(module,module.exports)||module.exports;if(typeof tool==='function')tool=tool(eruda);if(!tool?.init)throw Error('No Eruda panel returned');eruda.add(tool);eruda.show();"
        } else { action = "new Function(\(source))();" }
        let script = "const report=(ok,text)=>webkit.messageHandlers.testResult.postMessage({ok,text});addEventListener('error',e=>report(false,e.message));addEventListener('unhandledrejection',()=>report(false,'Unhandled promise rejection'));try{\(action)report(true,'Source ran on the sample. Check its expected behavior before saving.');}catch(e){report(false,String(e));}"
        // Base64 avoids allowing user source to terminate the HTML script element.
        let encoded = Data(script.utf8).base64EncodedString()
        view.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; form-action 'none'; base-uri 'none'"><title>Plugin sample</title><main><h1>Sample article</h1><nav>Home · Articles · Contact</nav><article><h2>Try your page tool</h2><p>This is sample content. Real websites have different selectors and restrictions.</p><button id="sample-button">Sample button</button></article></main><script>eval(new TextDecoder().decode(Uint8Array.from(atob('\(encoded)'),c=>c.charCodeAt(0))));</script>
        """, baseURL: URL(string: "https://preview.devtools.invalid/"))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { view.stopLoading(); view.configuration.userContentController.removeScriptMessageHandler(forName: "testResult"); view.loadHTMLString("", baseURL: nil) }
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let session: PluginTestSession
        var loadedMain = false
        init(_ session: PluginTestSession) { self.session = session }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let ok = body["ok"] as? Bool else { return }
            session.ran = ok; session.confirmed = false
            session.message = String((body["text"] as? String ?? "Preview updated").prefix(400))
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if !loadedMain && navigationAction.navigationType == .other { loadedMain = true; decisionHandler(.allow) }
            else { decisionHandler(.cancel) }
        }
    }
}
