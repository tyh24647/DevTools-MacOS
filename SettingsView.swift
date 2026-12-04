import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsOnboarding = false

    var body: some View {
        Form {
            SettingsOverviewSections()
            PluginTestingSettings()
            Section("Appearance") {
                Picker("Theme", selection: model.binding(\.appearance)) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Picker("Accent", selection: model.binding(\.accent)) {
                    ForEach(["blue", "purple", "mint", "pink", "orange"], id: \.self) { name in
                        Text(name.capitalized).tag(name)
                    }
                }
            }
            Section("DevTools") {
                SafariFeatureToggles()
                Button {
                    showsOnboarding = true
                } label: {
                    Label("View onboarding", systemImage: "hand.wave")
                }
                .accessibilityIdentifier("settings.onboarding")
                NavigationLink("Packages & automatic updates") {
                    PackagesView()
                }
                NavigationLink(model.isPro ? "Manage DevTools Pro" : "Unlock DevTools Pro") {
                    ProView()
                }
                NavigationLink("Safari & share sheet setup") {
                    SetupView()
                }
                NavigationLink("How matching works") {
                    RulesHelpView()
                }
                #if DEVTOOLS_INTERNAL_FEATURES
                NavigationLink("Media settings") {
                    MediaSettingsView()
                }
                #endif
            }
            Section("Privacy") {
                NavigationLink("Privacy information") {
                    PrivacyView()
                }
                Text("DevTools does not display ads or use an advertising SDK.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("About") {
                LabeledContent("App", value: "⚙︎ DevTools 1.0.0")
                LabeledContent("Developer", value: "u/tylerO056")
                Link("Developer website", destination: URL(string: "https://tylero056.com")!)
                Link("Developer GitHub", destination: URL(string: "https://github.com/tyh24647")!)
                NavigationLink("Acknowledgements & licenses") {
                    LicensesView()
                }
            }
        }
        .navigationTitle("Settings")
        .onAppear { model.reload() }
        .fullScreenCover(isPresented: $showsOnboarding) {
            OnboardingView()
        }
    }
}

struct SafariFeatureToggles: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Toggle("Enable DevTools", isOn: model.binding(\.enabled))
        if model.config.enabled {
            Toggle("Safari console", isOn: model.binding(\.showsSafariConsole))
                .padding(.leading, 16)
            if ReleaseFeatures.experimentalTools {
                Toggle("Video downloader", isOn: model.binding(\.showsVideoDownloader))
                    .padding(.leading, 16)
            }
        }
    }
}

struct OnboardingView: View {
    static let completionKey = "devtools.hasCompletedOnboarding"
    @AppStorage(OnboardingView.completionKey) private var hasCompletedOnboarding = false
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private struct Step {
        let title: String
        let symbol: String
        let summary: String
        let details: [(String, String)]
    }

    private let steps: [Step] = [
        Step(title: "Your web toolkit, on iPhone and iPad", symbol: "terminal",
             summary: "Inspect webpages, explore media, and keep your tools close at hand.",
             details: [("safari", "Browse with the built-in browser or use DevTools in Safari."),
                       ("list.bullet.rectangle", "Manage which sites the Safari extension can inspect in Safari Lists."),
                       ("wrench.and.screwdriver", "Find development utilities in the Tools tab.")]),
        Step(title: "Bring DevTools to Safari", symbol: "safari",
             summary: "Safari’s extension needs your permission before it can inspect a page.",
             details: [("1.circle", "Open Settings → Apps → Safari → Extensions."),
                       ("2.circle", "Choose DevTools and enable Allow Extension."),
                       ("3.circle", "Allow access to the websites you want to inspect, then reload the page."),
                       ("4.circle", "Open DevTools from Safari’s extensions menu or the floating console button.")]),
        Step(title: "Choose where your tools run", symbol: "checkmark.shield",
             summary: "Safari permissions and DevTools’ own page rules work together.",
             details: [("hand.raised", "Grant access only to websites you want the extension to inspect."),
                       ("checklist", "Use AllowLists and blacklists in Settings to narrow automatic injection."),
                       ("nosign", "Blacklists take priority. With ‘Run on every webpage’ off, only selected AllowList matches can run.")]),
        Step(title: "Start free. Add Pro when you need it.", symbol: "sparkles",
             summary: "Pro is optional and unlocks extra console tools and customization.",
             details: [("square.stack.3d.up", "Explore Pro tools such as Vue inspection and resource timing."),
                       ("creditcard", "Choose monthly, yearly, or lifetime access in Settings → Unlock DevTools Pro. All plans unlock the same Pro features."),
                       ("arrow.clockwise", "Already purchased? Use Restore Purchases. Reload Safari pages after unlocking Pro.")])
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Image(systemName: steps[page].symbol)
                            .font(.system(size: 52, weight: .medium))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(steps[page].title)
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text(steps[page].summary)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        ForEach(steps[page].details.indices, id: \.self) { index in
                            Label {
                                Text(steps[page].details[index].1)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: steps[page].details[index].0)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28)
                            }
                        }
                        if page == 1 {
                            NavigationLink("Safari setup details") { SetupView() }
                        }
                    }
                    .frame(maxWidth: 600, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .id(page)
                }
                VStack(spacing: 16) {
                    ProgressView(value: Double(page + 1), total: Double(steps.count))
                        .accessibilityLabel("Onboarding progress")
                        .accessibilityValue("Step \(page + 1) of \(steps.count)")
                    HStack {
                        if page > 0 {
                            Button("Back") { page -= 1 }
                                .accessibilityIdentifier("onboarding.back")
                        }
                        Spacer()
                        Text("\(page + 1) of \(steps.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(page == steps.count - 1 ? "Get started" : "Continue") {
                            if page == steps.count - 1 { finish() }
                            else { page += 1 }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("onboarding.continue")
                    }
                }
                .frame(maxWidth: 600)
                .padding(24)
            }
            .navigationTitle("Welcome to DevTools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Skip", action: finish)
                        .accessibilityIdentifier("onboarding.skip")
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func finish() {
        hasCompletedOnboarding = true
        dismiss()
    }
}

struct PrivacyView: View {
    var body: some View {
        List {
            Section("On your device") {
                Text("Lists, preferences and verified purchase access are stored on your device. The in-app browser stores browsing history, bookmarks, reading-list entries and cached tab screenshots locally. Websites store their own cookies and website data. The Safari console runs within the inspected page. DevTools has no analytics or browsing-history server.")
                Text("Eruda executes within the webpage. Page scripts can observe or interfere with developer tools. Treat data shown in a web console as part of that page, not as a private vault.")
            }
            Section("Network services") {
                Text("When update checks are enabled, the app contacts npm and jsDelivr for package metadata. Development builds may download packages. These services receive ordinary network metadata such as your IP address, but DevTools does not send them your lists or visited pages.")
                Text("Purchases are handled by Apple. DevTools does not send data to an advertising SDK.")
            }
            Section("Controls") {
                Text("Disable the Safari extension or revoke its website access in Settings to stop injection. Disable automatic updates to stop package checks. Remove the app to remove its locally stored data. Eruda may remember console settings in each website’s local storage; Safari’s website-data controls can remove them.")
            }
        }
        .navigationTitle("Privacy")
    }
}

struct LicensesView: View {
    @State private var licenses = ""

    var body: some View {
        ScrollView {
            Text(licenses)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Acknowledgements")
        .task {
            if let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "txt") {
                licenses = (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to load bundled notices."
            }
        }
    }
}
