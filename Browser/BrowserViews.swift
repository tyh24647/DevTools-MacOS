import SwiftUI
import WebKit
import AVKit
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
import ImageIO

struct BrowserView: View {
    @EnvironmentObject private var browser: BrowserController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tabDrag: CGFloat = 0
    @State private var switchingTab = false
    @State private var showingTabs = false
    @State private var browserBarsHidden = false
    @State private var keyboardVisible = false
    @State private var address = ""
    @State private var showingSiteMenu = false
    @State private var showingCookies = false
    @State private var pageScrollingUnlocked = true
    @State private var userAgent = ""
    @State private var desktopMode = false
    @State private var zoom = 100.0
    @State private var popupBlocker = true
    @State private var adBlocker = true
    @State private var hideElementMode = false

    var body: some View {
        GeometryReader { geometry in
          ZStack {
            if tabDrag != 0, let neighbor = browser.adjacentTab(direction: tabDrag < 0 ? -1 : 1) {
                BrowserTabPreview(tab: neighbor)
                    .offset(x: tabDrag + (tabDrag < 0 ? geometry.size.width : -geometry.size.width))
                    .allowsHitTesting(false)
            }
            if let tab = browser.current {
                SafariBrowserPage(tab: tab, browser: browser, address: $address,
                    showingSiteMenu: $showingSiteMenu, showingCookies: $showingCookies,
                    pageScrollingUnlocked: $pageScrollingUnlocked, showingTabs: $showingTabs,
                    browserBarsHidden: $browserBarsHidden,
                    tabSwipe: AnyGesture(tabSwipe(width: geometry.size.width)), pageOffset: tabDrag,
                    safeAreaInsets: geometry.safeAreaInsets, keyboardVisible: keyboardVisible, zoom: zoom)
                    .overlay { BrowserProcessRecovery(tab: tab) }
                    .id(tab.id)
                    .allowsHitTesting(!switchingTab)
                    .task { browser.setPageScrollingUnlocked(pageScrollingUnlocked, tab: tab) }
            } else {
                ContentUnavailableView("Open a website", systemImage: "safari")
                    .task { if browser.tabs.isEmpty { _ = browser.newTab() } }
            }
          }
        }
        .toolbarVisibility(browserBarsHidden || keyboardVisible ? .hidden : .visible, for: .tabBar)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .onChange(of: browser.selected) { _, _ in browserBarsHidden = false }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { browser.current?.capturePreview() }
        }
        .sheet(isPresented: $showingTabs) {
            BrowserTabOverview(browser: browser)
        }
        .sheet(item: $browser.filePicker) { DocumentPickerWrapper(picker: $0) }
        .sheet(isPresented: $showingSiteMenu) {
            SiteMenuView(searchEngine: $browser.searchEngine, userAgent: $userAgent, desktopMode: $desktopMode, zoom: $zoom,
                popupBlocker: $popupBlocker, adBlocker: $adBlocker, hideElementMode: $hideElementMode)
        }
        .sheet(isPresented: $showingCookies) {
            if let tab = browser.current {
                CookieManagerView(webView: tab.webView)
                    .presentationDetents([.medium, .large])
            }
        }
        #if DEVTOOLS_INTERNAL_FEATURES
        .sheet(item: $browser.playback) { NativeVideoPlayer(source: $0, browser: browser) }
        #endif
    }
    private func tabSwipe(width: CGFloat) -> some Gesture<DragGesture.Value> {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard !switchingTab else { return }
                guard abs(value.translation.width) > abs(value.translation.height),
                      browser.adjacentTab(direction: value.translation.width < 0 ? -1 : 1) != nil else {
                    tabDrag = 0
                    return
                }
                if tabDrag == 0 { browser.current?.capturePreview() }
                tabDrag = max(-width, min(width, value.translation.width))
            }
            .onEnded { value in
                guard !switchingTab else { return }
                let direction = tabDrag < 0 ? -1 : 1
                let dragged = direction == -1 ? -value.translation.width : value.translation.width
                let projected = direction == -1 ? -value.predictedEndTranslation.width : value.predictedEndTranslation.width
                guard abs(tabDrag) > 0,
                      max(dragged, projected) > width * 0.3,
                      let target = browser.adjacentTab(direction: direction) else {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { tabDrag = 0 }
                    return
                }
                switchingTab = true
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25), completionCriteria: .removed) {
                    tabDrag = direction == -1 ? -width : width
                } completion: {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        browser.selected = target.id
                        tabDrag = 0
                        switchingTab = false
                    }
                }
            }
    }

}

private struct SafariBrowserPage: View {
    @EnvironmentObject private var media: MediaLibrary
    @ObservedObject var tab: BrowserTab
    @ObservedObject var browser: BrowserController
    @Binding var address: String
    @Binding var showingSiteMenu: Bool
    @Binding var showingCookies: Bool
    @Binding var pageScrollingUnlocked: Bool
    @Binding var showingTabs: Bool
    @Binding var browserBarsHidden: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tabSwipe: AnyGesture<DragGesture.Value>
    let pageOffset: CGFloat
    let safeAreaInsets: EdgeInsets
    let keyboardVisible: Bool
    let zoom: Double
    @FocusState private var editingAddress: Bool
    @State private var addressSelection: TextSelection?
    @State private var showingDetectedMedia = false
    @State private var showingExtractedImages = false
    @State private var manualMediaURL = ""
    @State private var mediaToSave: PageMedia?
    @State private var controlsHeight: CGFloat = 64

    private var showsBrowserControls: Bool {
        editingAddress || (!browserBarsHidden && !keyboardVisible)
    }

    private var showsHostname: Bool {
        !editingAddress && !tab.address.isEmpty && tab.address != "about:blank"
    }

#if DEVTOOLS_INTERNAL_FEATURES
    private var currentTransfer: MediaTransfer? {
        let transfers = media.transfers.filter { $0.source.tabID == tab.id }
        return transfers.first { !$0.finished } ?? transfers.first { transfer in
            tab.discoveredMedia.contains { $0.discoveryKey == transfer.source.discoveryKey }
        }
    }

#endif
    var body: some View {
        ZStack {
            BrowserPage(tab: tab, zoom: zoom / 100, topInset: safeAreaInsets.top,
                        bottomInset: keyboardVisible ? 0 : safeAreaInsets.bottom + (showsBrowserControls ? controlsHeight : 0)) { hidden in
                guard !editingAddress, !keyboardVisible, !tab.address.isEmpty, browserBarsHidden != hidden else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { browserBarsHidden = hidden }
            }
                .ignoresSafeArea(.all, edges: [.top, .bottom])
            if tab.address.isEmpty || tab.address == "about:blank" {
                BrowserStartPage(browser: browser, controlsHeight: controlsHeight)
            }
        }
            .offset(x: pageOffset)
#if DEVTOOLS_INTERNAL_FEATURES
            .overlay(alignment: .topTrailing) {
                Group {
                    if ReleaseFeatures.experimentalTools, let transfer = currentTransfer {
                        NativeTransferControl(transfer: transfer, media: media) { showingDetectedMedia = true }
                    } else if ReleaseFeatures.experimentalTools && !tab.discoveredMedia.isEmpty {
                        Button { showingDetectedMedia = true } label: {
                            Image(systemName: "arrow.down").font(.system(size: 22)).frame(width: 48, height: 48)
                        }.accessibilityLabel("Download media or inspect detected media")
                    }
                }
                .modifier(BrowserGlassSurface()).padding(12)
            }
#endif
            .overlay(alignment: .bottom) {
                if showsBrowserControls {
                    Group {
                        if #available(iOS 26, *) {
                            GlassEffectContainer(spacing: 12) { controls }
                        } else { controls }
                    }
                    .padding(.horizontal, editingAddress ? 8 : 12)
                    .padding(.vertical, editingAddress ? 4 : 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
#if DEVTOOLS_INTERNAL_FEATURES
            .sheet(isPresented: $showingDetectedMedia, onDismiss: {
                if let source = mediaToSave {
                    mediaToSave = nil
                    browser.media.pending = source
                }
            }) {
                BrowserFittingSheet("Media Tools") {
                    Toggle(isOn: $browser.passiveMediaMode) {
                        Label("Passive media detection", systemImage: "waveform")
                    }
                    Toggle(isOn: $browser.bufferCaptureEnabled) {
                        Label("Buffer recording", systemImage: "record.circle")
                    }
                    .disabled(browser.passiveMediaMode)
                    Text("Reload the page after changing media detection or recording settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Divider()
                    Text("Detected Media").font(.headline)
                    if !tab.discoveredMedia.isEmpty {
                        ForEach(tab.discoveredMedia.sorted { left, right in
                            if left.hls != right.hls { return left.hls }
                            return (left.durationHint ?? 0) > (right.durationHint ?? 0)
                        }) { source in
                            Button {
                                mediaToSave = source
                                showingDetectedMedia = false
                            } label: {
                                DetectedMediaRow(source: source, webView: tab.webView)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Text("No MP4 or .m3u8 requests observed yet.").foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Save from a URL") {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("Paste .m3u8 or video URL", text: $manualMediaURL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                                .textFieldStyle(.roundedBorder)
                            Button("Save from URL") {
                                guard let url = URL(string: manualMediaURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                                      ["http", "https"].contains(url.scheme ?? ""), url.host != nil, url.user == nil, url.password == nil else {
                                    browser.notice = "Enter an HTTP(S) media URL."; return
                                }
                                mediaToSave = PageMedia(url: url.absoluteString, page: tab.address, tabID: tab.id,
                                    title: tab.title, hls: url.absoluteString.lowercased().contains(".m3u8"), mime: "video/unknown")
                                showingDetectedMedia = false
                            }
                            .disabled(manualMediaURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(.top, 8)
                    }
                    DisclosureGroup("Detection status") {
                        VStack(alignment: .leading, spacing: 8) {
                            if tab.mediaDiagnostics.isEmpty { Text("Waiting for the page observer. Reload the page if this does not update.") }
                            ForEach(tab.mediaDiagnostics.keys.sorted(), id: \.self) { host in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(host).font(.headline)
                                    Text(tab.mediaDiagnostics[host] ?? "").font(.caption).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(.top, 8)
                    }
                }
            }
#endif
            .sheet(isPresented: $showingExtractedImages) {
                BrowserImageGallery(browser: browser, tab: tab)
            }
            .onReceive(tab.$address) { value in if !editingAddress { address = value } }
            .onChange(of: editingAddress) { _, editing in
                if editing {
                    addressSelection = TextSelection(range: address.startIndex..<address.endIndex)
                } else {
                    addressSelection = nil
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: editingAddress)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if !editingAddress {
                Button { tab.webView.goBack() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 48, height: 48)
                }
                .disabled(!tab.canBack).accessibilityLabel("Back")
                .modifier(BrowserRoundGlassSurface())
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                if !editingAddress {
                    Menu {
                        Button("Page options", systemImage: "gearshape") { showingSiteMenu = true }
                        if let url = tab.webView.url, ["https", "http"].contains(url.scheme ?? "") {
                            ShareLink(item: url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            Button("Extract Images", systemImage: "photo.on.rectangle.angled") {
                                showingExtractedImages = true
                            }
                            let saved = browser.bookmarks.contains { $0.url == url.absoluteString }
                            Button(saved ? "Remove bookmark" : "Add bookmark", systemImage: saved ? "bookmark.slash" : "bookmark") {
                                browser.toggleBookmark(url: url, title: tab.title)
                            }
                            let inReadingList = browser.readingList.contains { $0.url == url.absoluteString }
                            Button(inReadingList ? "Remove from Reading List" : "Add to Reading List", systemImage: "eyeglasses") {
                                browser.toggleReadingList(url: url, title: tab.title)
                            }
                        }
                        if ReleaseFeatures.experimentalTools {
                            Button("Media Tools", systemImage: "film") { showingDetectedMedia = true }
                        }
                        Button("Show console", systemImage: "terminal") { browser.command("show") }.disabled(browser.passiveMediaMode)
                        Button("Hide console", systemImage: "eye.slash") { browser.command("hide") }.disabled(browser.passiveMediaMode)
                        Toggle(isOn: $browser.rules.enabled) { Label("Enable browser tools", systemImage: "wrench.and.screwdriver") }
                        Toggle(isOn: $pageScrollingUnlocked) { Label("Disable page scroll blocking", systemImage: "lock.open") }
                            .onChange(of: pageScrollingUnlocked) { _, value in browser.setPageScrollingUnlocked(value) }
                        Button("Manage Cookies", systemImage: "key") { showingCookies = true }
                    } label: { Image(systemName: "textformat").frame(width: 28, height: 44) }
                    .accessibilityLabel("Page and developer tools")
                }
                TextField("Search or enter website", text: $address, selection: $addressSelection)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.go).focused($editingAddress).font(.callout).lineLimit(1)
                    .onSubmit { editingAddress = false; browser.navigate(address) }
                    .accessibilityIdentifier("browser-address")
                    .opacity(showsHostname ? 0 : 1)
                    .accessibilityHidden(showsHostname)
                    .allowsHitTesting(!showsHostname)
                    .overlay {
                        if showsHostname {
                            Button {
                                address = tab.address
                                editingAddress = true
                            } label: {
                                HStack(spacing: 6) {
                                    BrowserSiteIcon(page: tab.webView.url, icon: tab.faviconURL)
                                    Text(tab.webView.url?.host ?? "Local page")
                                }
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .accessibilityHint("Edit the full website address")
                        }
                    }
                if editingAddress {
                    if !address.isEmpty {
                        Button {
                            addressSelection = nil
                            address = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 36, height: 44)
                        }
                        .accessibilityLabel("Clear address")
                    }
                } else if tab.webView.url != nil {
                    Button { tab.webView.reload() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Reload")
                }
            }
            .padding(.leading, editingAddress ? 16 : 10)
            .padding(.trailing, 6)
            .frame(minHeight: 48)
            .overlay(alignment: .bottom) {
                if tab.progress > 0 && tab.progress < 1 { ProgressView(value: tab.progress).padding(.horizontal, 16) }
            }
            .modifier(BrowserGlassSurface(clear: editingAddress))
            .overlay {
                Capsule().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.22), .clear, .white.opacity(0.10)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            }
            .highPriorityGesture(tabSwipe, including: editingAddress ? .subviews : .all)
            .accessibilityAction(named: "Previous tab") {
                if let target = browser.adjacentTab(direction: -1) { browser.selected = target.id }
            }
            .accessibilityAction(named: "Next tab") {
                if let target = browser.adjacentTab(direction: 1) { browser.selected = target.id }
            }
            if editingAddress {
                Button {
                    address = tab.address
                    editingAddress = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 48, height: 48)
                }
                .accessibilityLabel("Cancel address editing")
                .modifier(BrowserRoundGlassSurface(clear: true))
            } else {
                Button {
                    tab.capturePreview()
                    showingTabs = true
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 48, height: 48)
                }
                .accessibilityLabel("Tabs and navigation: \(browser.tabs.count) tabs")
                .accessibilityHint("Opens tab previews. Touch and hold for navigation actions.")
                .modifier(BrowserRoundGlassSurface())
                .contextMenu {
                    Button("Forward", systemImage: "chevron.right") { tab.webView.goForward() }.disabled(!tab.canForward)
                    if let url = tab.webView.url { ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") } }
                    Divider()
                    ForEach(browser.tabs) { item in Button(item.title) { browser.selected = item.id } }
                    Button("New tab", systemImage: "plus") { _ = browser.newTab() }
                    Button("Close tab", role: .destructive) { browser.close(tab) }
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct BrowserFittingSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 240
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(idealHeight: contentHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(idealWidth: 480)
        .presentationSizing(.fitted)
        .presentationContentInteraction(.scrolls)
    }
}

private struct BrowserImage: Identifiable {
    let url: URL
    let fallbacks: [URL]
    var id: URL { url }
}

private final class BrowserImageLoader {
    private let http: MediaHTTP

    init(page: URL, cookies: [HTTPCookie], userAgent: String?) {
        // Images can come from other hosts. Don't send them the page's path or query.
        var origin = URLComponents()
        origin.scheme = page.scheme
        origin.host = page.host
        origin.port = page.port
        origin.path = "/"
        http = MediaHTTP(page: origin.url ?? URL(fileURLWithPath: "/"), cookies: cookies,
                         userAgent: userAgent, limit: 32 * 1024 * 1024)
    }

    deinit { http.close() }

    func original(_ image: BrowserImage) async throws -> (Data, CGImageSource, URL) {
        for url in [image.url] + image.fallbacks {
            try Task.checkCancellation()
            if let (data, _) = try? await http.data(url, maximum: 32 * 1024 * 1024),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               CGImageSourceGetCount(source) > 0 {
                return (data, source, url)
            }
        }
        try Task.checkCancellation()
        throw MediaFailure.invalid("The image could not be loaded.")
    }

    func preview(_ image: BrowserImage, pixels: Int) async throws -> (UIImage, URL) {
        let (_, source, url) = try await original(image)
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary) else { throw MediaFailure.invalid("This image format could not be previewed.") }
        return (UIImage(cgImage: thumbnail), url)
    }
}

private struct BrowserImageGallery: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var browser: BrowserController
    let tab: BrowserTab
    @State private var images: [BrowserImage] = []
    @State private var loader: BrowserImageLoader?
    @State private var preview: BrowserImage?
    @State private var sharing: BrowserImage?
    @State private var error: String?
    @State private var resolvedURLs: [URL: URL] = [:]

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Images unavailable", systemImage: "photo.badge.exclamationmark", description: Text(error))
                } else if let loader {
                    if images.isEmpty {
                        ContentUnavailableView("No images found", systemImage: "photo.on.rectangle",
                                               description: Text("Load the page’s images and try again."))
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], spacing: 12) {
                                ForEach(images) { image in
                                    Button { preview = image } label: {
                                        BrowserImageTile(image: image, loader: loader) { resolvedURLs[image.id] = $0 }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Preview image")
                                    .contextMenu {
                                        Button("Share or Save Image", systemImage: "square.and.arrow.up") { sharing = image }
                                        Button("Open Image in New Tab", systemImage: "plus.square.on.square") {
                                            if browser.newTab(url: resolvedURLs[image.id] ?? image.url) != nil { dismiss() }
                                        }
                                        .disabled(browser.tabs.count >= 12)
                                    }
                                }
                            }
                            .padding()
                        }
                    }
                } else {
                    ProgressView("Finding images…")
                }
            }
            .navigationTitle("Extracted Images")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            do {
                guard let page = tab.webView.url else { throw MediaFailure.invalid("The page is unavailable.") }
                let results = try await browser.extractImages(from: tab)
                let cookies = await tab.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let userAgent = try? await tab.webView.evaluateJavaScript("navigator.userAgent") as? String
                try Task.checkCancellation()
                guard tab.webView.url == page else { throw MediaFailure.invalid("The page changed. Open Extract Images again.") }
                images = results.compactMap { urls in
                    urls.first.map { BrowserImage(url: $0, fallbacks: Array(urls.dropFirst())) }
                }
                loader = BrowserImageLoader(page: page, cookies: cookies, userAgent: userAgent)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
        .fullScreenCover(item: $preview) { image in
            if let loader { BrowserImagePreview(image: image, loader: loader) }
        }
        .sheet(item: $sharing) { image in
            if let loader { BrowserImageShare(image: image, loader: loader) }
        }
    }
}

private struct BrowserImageTile: View {
    let image: BrowserImage
    let loader: BrowserImageLoader
    let onLoad: (URL) -> Void
    @State private var thumbnail: UIImage?
    @State private var failed = false

    var body: some View {
        Color.secondary.opacity(0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
            .task {
                guard thumbnail == nil else { return }
                do {
                    let (thumbnail, url) = try await loader.preview(image, pixels: 288)
                    try Task.checkCancellation()
                    self.thumbnail = thumbnail
                    onLoad(url)
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
    }
}

private struct BrowserImagePreview: View {
    @Environment(\.dismiss) private var dismiss
    let image: BrowserImage
    let loader: BrowserImageLoader
    @State private var rendered: UIImage?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let rendered {
                    Image(uiImage: rendered).resizable().scaledToFit().accessibilityLabel("Extracted image")
                } else if let error {
                    ContentUnavailableView("Preview unavailable", systemImage: "photo.badge.exclamationmark", description: Text(error))
                } else {
                    ProgressView("Loading image…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Image Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            do { rendered = try await loader.preview(image, pixels: 3072).0 }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct BrowserImageShare: View {
    let image: BrowserImage
    let loader: BrowserImageLoader
    @State private var file: URL?
    @State private var error: String?

    var body: some View {
        Group {
            if let file {
                ImageActivitySheet(file: file)
            } else if let error {
                BrowserFittingSheet("Share Image") { Text(error) }
            } else {
                ProgressView("Preparing image…")
                    .presentationDetents([.medium])
            }
        }
        .task {
            do {
                let (data, source, _) = try await loader.original(image)
                try Task.checkCancellation()
                let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("Image").appendingPathExtension(type?.preferredFilenameExtension ?? "image")
                do { try data.write(to: url, options: .atomic) }
                catch { try? FileManager.default.removeItem(at: folder); throw error }
                file = url
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onDisappear {
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
    }

    private struct ImageActivitySheet: UIViewControllerRepresentable {
        @Environment(\.dismiss) private var dismiss
        let file: URL

        func makeUIViewController(context: Context) -> UIActivityViewController {
            let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            controller.completionWithItemsHandler = { _, _, _, _ in dismiss() }
            return controller
        }

        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }
}

private struct BrowserStartPage: View {
    private enum Section: String, CaseIterable, Identifiable {
        case start = "Start Page"
        case bookmarks = "Bookmarks"
        case readingList = "Reading List"
        case history = "History"

        var id: Self { self }

        var icon: String {
            switch self {
            case .start: "square.grid.3x3.fill"
            case .bookmarks: "book"
            case .readingList: "eyeglasses"
            case .history: "clock"
            }
        }
    }

    @ObservedObject var browser: BrowserController
    let controlsHeight: CGFloat
    @State private var section = Section.start
    @State private var photo: PhotosPickerItem?
    @State private var wallpaper: UIImage?
    @State private var choosingWallpaper = false

    private var wallpaperURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("browser-wallpaper.jpg")
    }

    private var recentSites: [HistoryEntry] {
        var hosts = Set<String>()
        var sites: [HistoryEntry] = []
        for entry in browser.history.reversed() {
            guard let url = URL(string: entry.url), ["http", "https"].contains(url.scheme ?? ""),
                  let host = url.host, hosts.insert(host.lowercased()).inserted else { continue }
            sites.append(entry)
            if sites.count == 8 { break }
        }
        return sites
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Browse saved sites", selection: $section) {
                ForEach(Section.allCases) { item in
                    Label(item.rawValue, systemImage: item.icon)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel(item.rawValue)
                        .tag(item)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .modifier(BrowserGlassSurface())
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: 720)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    switch section {
                    case .start:
                        startContent
                    case .bookmarks:
                        siteGrid("Bookmarks", sites: browser.bookmarks, empty: "Add a bookmark from the page menu.", bookmarks: true)
                    case .readingList:
                        siteList("Reading List", sites: browser.readingList, empty: "Save a page from the page menu to read it later.")
                    case .history:
                        siteList("History", sites: Array(browser.history.reversed()), empty: "Sites you visit will appear here.")
                    }
                }
                .padding(20)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, controlsHeight)
            }
            .id(section)
        }
        .background {
            GeometryReader { geometry in
                if let wallpaper {
                    Image(uiImage: wallpaper)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .overlay(Color.black.opacity(0.48))
                } else {
                    Rectangle().fill(.background)
                }
            }
            .ignoresSafeArea(.all, edges: [.top, .bottom])
        }
        .photosPicker(isPresented: $choosingWallpaper, selection: $photo, matching: .images)
        .environment(\.colorScheme, wallpaper == nil ? systemColorScheme : .dark)
        .task {
            wallpaper = UIImage(contentsOfFile: wallpaperURL.path)
        }
        .task(id: photo) {
            guard let photo else { return }
            await saveWallpaper(photo)
        }
    }

    @ViewBuilder
    private var startContent: some View {
        HStack {
            Text("Start Page").font(.largeTitle.bold())
            Spacer()
            Menu {
                Button("Choose wallpaper", systemImage: "photo") {
                    choosingWallpaper = true
                }
                if wallpaper != nil {
                    Button("Reset wallpaper", systemImage: "arrow.uturn.backward", action: resetWallpaper)
                }
            } label: {
                Image(systemName: "photo.on.rectangle").padding(12)
            }
            .accessibilityLabel("Start page wallpaper")
            .modifier(BrowserRoundGlassSurface())
        }
        siteGrid("Bookmarks", sites: browser.bookmarks, empty: "Add a bookmark from the page menu.", bookmarks: true)
        siteGrid("Recent Sites", sites: recentSites, empty: "Sites you visit will appear here.", bookmarks: false)
    }

    @Environment(\.colorScheme) private var systemColorScheme

    private func siteList(_ title: String, sites: [HistoryEntry], empty: String) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if sites.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(sites) { site in
                Button { browser.navigate(site.url) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(site.title.isEmpty ? site.url : site.title).lineLimit(1)
                        Text(URL(string: site.url)?.host ?? site.url)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.thinMaterial, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if section == .readingList, let url = URL(string: site.url) {
                        Button("Remove from Reading List", role: .destructive) {
                            browser.toggleReadingList(url: url, title: site.title)
                        }
                    }
                }
            }
        }
    }

    private func siteGrid(_ title: String, sites: [HistoryEntry], empty: String, bookmarks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if sites.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 12)], alignment: .leading, spacing: 16) {
                    ForEach(sites) { site in
                        Button { browser.navigate(site.url) } label: {
                            VStack(spacing: 8) {
                                BrowserSiteIcon(page: URL(string: site.url),
                                                icon: URL(string: site.url).flatMap(BrowserTab.origin).flatMap { browser.siteIcons[$0] },
                                                size: 25)
                                    .frame(width: 52, height: 52)
                                    .modifier(BrowserRoundGlassSurface())
                                Text(site.title.isEmpty ? site.url : site.title)
                                    .font(.caption)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if bookmarks, let url = URL(string: site.url) {
                                Button("Remove bookmark", systemImage: "bookmark.slash", role: .destructive) {
                                    browser.toggleBookmark(url: url, title: site.title)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func saveWallpaper(_ photo: PhotosPickerItem) async {
        do {
            guard let data = try await photo.loadTransferable(type: Data.self),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1800
                  ] as CFDictionary) else {
                browser.notice = "This photo could not be used as a wallpaper."
                return
            }
            try Task.checkCancellation()
            let image = UIImage(cgImage: thumbnail)
            guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
            try FileManager.default.createDirectory(at: wallpaperURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: wallpaperURL, options: .atomic)
            wallpaper = image
        } catch is CancellationError {
            return
        } catch {
            browser.notice = "The wallpaper could not be saved."
        }
    }

    private func resetWallpaper() {
        do {
            try FileManager.default.removeItem(at: wallpaperURL)
            wallpaper = nil
            photo = nil
        } catch {
            browser.notice = "The wallpaper could not be reset."
        }
    }
}

private struct BrowserTabPreview: View {
    @ObservedObject var tab: BrowserTab
    var body: some View {
        GeometryReader { geometry in
            if let image = tab.preview {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top).clipped()
            } else {
                ContentUnavailableView(tab.title, systemImage: "globe", description: Text(tab.address))
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }.background(Color(uiColor: .systemBackground))
    }
}

private struct BrowserSiteIcon: View {
    let page: URL?
    let icon: URL?
    var size: CGFloat = 18

    private var fallbackURL: URL? {
        page.flatMap(BrowserTab.origin).flatMap { URL(string: $0 + "/favicon.ico") }
    }

    var body: some View {
        AsyncImage(url: icon ?? fallbackURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else if phase.error != nil, icon != nil, icon != fallbackURL {
                AsyncImage(url: fallbackURL) { fallback in
                    if let image = fallback.image { image.resizable().scaledToFit() }
                    else { Image(systemName: "globe") }
                }
            } else {
                Image(systemName: "globe")
            }
        }
        .font(.system(size: size))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct BrowserTabOverview: View {
    private enum Sort: String, CaseIterable {
        case custom = "Custom Order"
        case recent = "Last Visited"
        case opened = "Last Opened"
        case hostname = "Hostname A–Z"
    }

    private enum Grouping: String, CaseIterable {
        case none = "None"
        case date = "Date opened"
        case website = "Website"
    }

    @ObservedObject var browser: BrowserController
    @Environment(\.dismiss) private var dismiss
    @AppStorage("browser-tab-list-mode") private var listMode = false
    @AppStorage("browser-tab-sort") private var sort = Sort.custom
    @AppStorage("browser-tab-grouping") private var grouping = Grouping.none
    @AppStorage("browser-tab-previews") private var showPreviews = true
    @AppStorage("browser-tab-columns") private var columns = 2
    @GestureState private var magnification: CGFloat = 1

    private var displayedColumns: Int {
        min(5, max(1, Int((CGFloat(min(5, max(1, columns))) / magnification).rounded())))
    }

    private func host(_ tab: BrowserTab) -> String {
        tab.webView.url?.host?.lowercased() ?? "Start Page"
    }

    private var sections: [(name: String, tabs: [BrowserTab])] {
        let ordered: [BrowserTab]
        switch sort {
        case .custom: ordered = browser.tabs
        case .recent: ordered = browser.tabs.sorted { $0.lastVisited > $1.lastVisited }
        case .opened: ordered = browser.tabs.sorted { $0.openedAt > $1.openedAt }
        case .hostname: ordered = browser.tabs.sorted { host($0).localizedStandardCompare(host($1)) == .orderedAscending }
        }
        switch grouping {
        case .none: return [("", ordered)]
        case .website:
            return Dictionary(grouping: ordered, by: host)
                .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
                .map { ($0.key, $0.value) }
        case .date:
            return Dictionary(grouping: ordered) { Calendar.current.startOfDay(for: $0.openedAt) }
                .sorted { $0.key > $1.key }
                .map { ($0.key.formatted(date: .abbreviated, time: .omitted), $0.value) }
        }
    }

    var body: some View {
        BrowserFittingSheet("Tabs") {
            HStack {
                Button("New tab", systemImage: "plus") {
                    if browser.newTab() != nil { dismiss() }
                }
                .disabled(browser.tabs.count >= 12)
                .buttonStyle(.glass)
                Spacer()
                Menu("Sort tabs", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort tabs", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    Picker("Group tabs", selection: $grouping) {
                        ForEach(Grouping.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Show page previews", isOn: $showPreviews)
                }
                .buttonStyle(.glass)
            }
            Picker("Tab layout", selection: $listMode) {
                Label("Grid", systemImage: "square.grid.2x2").tag(false)
                Label("List", systemImage: "list.bullet").tag(true)
            }
            .pickerStyle(.segmented)
            if !listMode {
                Stepper("\(displayedColumns) columns", value: $columns, in: 1...5)
                    .accessibilityLabel("Grid columns")
            }

            ForEach(sections, id: \.name) { section in
                if !section.name.isEmpty {
                    Text(section.name).font(.headline).accessibilityAddTraits(.isHeader)
                }
                if listMode {
                    VStack(spacing: 8) {
                        ForEach(section.tabs) { tab in reorderableTab(tab) }
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: displayedColumns), spacing: 10) {
                        ForEach(section.tabs) { tab in reorderableTab(tab) }
                    }
                    .simultaneousGesture(MagnificationGesture()
                        .updating($magnification) { value, state, _ in state = value }
                        .onEnded { value in
                            columns = min(5, max(1, Int((CGFloat(columns) / value).rounded())))
                        })
                }
            }
        }
    }

    @ViewBuilder
    private func reorderableTab(_ tab: BrowserTab) -> some View {
        if sort == .custom && grouping == .none {
            tabItem(tab)
                .draggable(tab.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let item = items.first, let id = UUID(uuidString: item) else { return false }
                    return browser.moveTab(id, to: tab.id)
                }
        } else {
            tabItem(tab)
        }
    }

    private func tabItem(_ tab: BrowserTab) -> some View {
        Button {
            browser.selected = tab.id
            dismiss()
        } label: {
            if listMode {
                HStack(spacing: 12) {
                    BrowserSiteIcon(page: tab.webView.url, icon: tab.faviconURL)
                    if showPreviews, tab.preview != nil {
                        BrowserTabPreview(tab: tab).frame(width: 48, height: 42).clipped()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tab.title).lineLimit(1)
                        Text(host(tab)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(12)
                .padding(.trailing, 42)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if showPreviews {
                        BrowserTabPreview(tab: tab).aspectRatio(0.74, contentMode: .fit)
                    }
                    HStack(spacing: 4) {
                        BrowserSiteIcon(page: tab.webView.url, icon: tab.faviconURL, size: 14)
                        Text(tab.title).font(.caption).lineLimit(1)
                    }
                    .padding(6)
                    .padding(.trailing, showPreviews ? 0 : 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .overlay {
            if tab.id == browser.selected {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button("Close \(tab.title)", systemImage: "xmark") { browser.close(tab) }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .padding(6)
        }
    }
}

#if DEVTOOLS_INTERNAL_FEATURES
private struct NativeTransferControl: View {
    @ObservedObject var transfer: MediaTransfer
    let media: MediaLibrary
    let showMedia: () -> Void
    private var canStop: Bool { transfer.live && !transfer.captureEnded && transfer.state != "Finishing captured media" }
    private var progress: Double { transfer.finished && transfer.error == nil ? 1 : min(0.99, max(0, transfer.progress ?? 0)) }
    var body: some View {
        Button {
            if canStop { media.stop(transfer) } else { showMedia() }
        } label: {
            ZStack {
                Circle().stroke(.secondary.opacity(0.25), lineWidth: 3)
                Circle().trim(from: 0, to: progress)
                    .stroke(transfer.finished && transfer.error == nil ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: canStop ? "stop.fill" : transfer.finished && transfer.error == nil ? "checkmark" : transfer.captureEnded && !transfer.finished ? "hourglass" : "arrow.down")
                    .font(.system(size: 20))
            }.padding(4).frame(width: 48, height: 48)
        }
        .accessibilityLabel(canStop ? "Stop livestream recording" : transfer.finished && transfer.error == nil ? "Video saved; show detected media" : "Show media download status")
        .accessibilityValue(transfer.live ? transfer.state : "\(Int(progress * 100)) percent")
    }
}

#endif
private struct BrowserRoundGlassSurface: ViewModifier {
    var clear = false

    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.glassEffect((clear ? Glass.clear : .regular).interactive(), in: .circle) }
        else { content.background(.ultraThinMaterial, in: Circle()) }
    }
}

private struct BrowserGlassSurface: ViewModifier {
    var clear = false

    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.glassEffect((clear ? Glass.clear : .regular).interactive(), in: .capsule) }
        else { content.background(.ultraThinMaterial, in: Capsule()) }
    }
}

#if DEVTOOLS_INTERNAL_FEATURES
private struct NativeVideoPlayer: View {
    let source: BrowserPlayback
    @ObservedObject var browser: BrowserController
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()
    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .navigationTitle("Video player").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .task {
                    guard let tab = browser.tabs.first(where: { $0.id == source.tabID }) else { return }
                    let cookies = await tab.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                    let asset = AVURLAsset(url: source.url, options: [AVURLAssetHTTPCookiesKey: cookies])
                    player.replaceCurrentItem(with: AVPlayerItem(asset: asset)); player.play()
                }
                .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
        }
    }
}

#endif
private struct DocumentPickerWrapper: UIViewControllerRepresentable {
    let picker: BrowserFilePicker
    func makeCoordinator() -> Coordinator { Coordinator(picker) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let view = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        view.allowsMultipleSelection = picker.multiple
        view.delegate = context.coordinator
        return view
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let picker: BrowserFilePicker
        private var completed = false
        init(_ picker: BrowserFilePicker) { self.picker = picker }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
        private func finish(_ urls: [URL]?) {
            guard !completed else { return }
            completed = true
            picker.completion(urls)
        }
        deinit {
            if !completed { picker.completion(nil) }
        }
    }
}

private struct SiteMenuView: View {
    @Binding var searchEngine: BrowserSearchEngine
    @Binding var userAgent: String
    @Binding var desktopMode: Bool
    @Binding var zoom: Double
    @Binding var popupBlocker: Bool
    @Binding var adBlocker: Bool
    @Binding var hideElementMode: Bool

    var body: some View {
        BrowserFittingSheet("Page Settings") {
            VStack(alignment: .leading, spacing: 12) {
                    Picker(selection: $searchEngine) {
                        ForEach(BrowserSearchEngine.allCases) { engine in Text(engine.rawValue).tag(engine) }
                    } label: {
                        Label("Default search engine", systemImage: "magnifyingglass")
                    }
                    Divider()
                    Text("User Agent").font(.headline)
                    TextField("User Agent String", text: $userAgent)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .textFieldStyle(.roundedBorder)
                    Toggle("Desktop Mode", isOn: $desktopMode)
                    Divider()
                    Text("Zoom").font(.headline)
                    Slider(value: $zoom, in: 50...200, step: 10) {
                        Text("Zoom")
                    }
                    Text("\(Int(zoom))%")
                    Divider()
                    Text("Blocking").font(.headline)
                    Toggle("Popup Blocker", isOn: $popupBlocker)
                    Toggle("Ad Blocker", isOn: $adBlocker)
                    Toggle("Hide Element Mode", isOn: $hideElementMode)
            }
        }
    }
}

// BrowserPage is a wrapper for WKWebView for the given tab
private struct BrowserPage: UIViewRepresentable {
    let tab: BrowserTab
    let zoom: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let setBarsHidden: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(tab: tab) }

    func makeUIView(context: Context) -> BrowserViewport {
        let view = tab.webView
        view.scrollView.alwaysBounceVertical = true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        view.scrollView.refreshControl = refresh
        context.coordinator.view = view
        context.coordinator.scrollObservation = view.scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak coordinator = context.coordinator] _, change in
            guard let old = change.oldValue?.y, let new = change.newValue?.y else { return }
            MainActor.assumeIsolated { coordinator?.handleScroll(from: old, to: new) }
        }
        let historyPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.edgePan(_:)))
        historyPan.maximumNumberOfTouches = 1
        historyPan.delegate = context.coordinator
        view.scrollView.panGestureRecognizer.require(toFail: historyPan)
        view.addGestureRecognizer(historyPan)
        context.coordinator.historyPan = historyPan
        context.coordinator.loadingObservation = view.observe(\.isLoading, options: [.new]) { [weak coordinator = context.coordinator] webView, _ in
            Task { @MainActor in
                if !webView.isLoading { coordinator?.finishNavigationIfReady() }
            }
        }
        return BrowserViewport(webView: view)
    }

    func updateUIView(_ viewport: BrowserViewport, context: Context) {
        context.coordinator.setBarsHidden = setBarsHidden
        viewport.update(zoom: zoom, topInset: topInset, bottomInset: bottomInset)
    }

    static func dismantleUIView(_ viewport: BrowserViewport, coordinator: Coordinator) {
        let view = viewport.webView
        coordinator.tab?.capturePreview()
        coordinator.clearTransition()
        coordinator.loadingObservation = nil
        coordinator.scrollObservation = nil
        if let historyPan = coordinator.historyPan { view.removeGestureRecognizer(historyPan) }
        coordinator.historyPan = nil
        view.scrollView.refreshControl?.endRefreshing()
        view.scrollView.refreshControl = nil
    }

    final class BrowserViewport: UIView {
        let webView: WKWebView
        private var zoom: CGFloat = 1
        private var insets: UIEdgeInsets = .zero

        init(webView: WKWebView) {
            self.webView = webView
            super.init(frame: .zero)
            clipsToBounds = true
            addSubview(webView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(webView:)") }

        func update(zoom: CGFloat, topInset: CGFloat, bottomInset: CGFloat) {
            let insets = UIEdgeInsets(top: topInset / zoom, left: 0, bottom: bottomInset / zoom, right: 0)
            guard self.zoom != zoom || self.insets != insets else { return }
            self.zoom = zoom
            self.insets = insets
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Reserve the browser chrome in the actual layout viewport. A scroll
            // inset alone lets fixed-position page tools extend behind the controls.
            let pageHeight = max(0, bounds.height - insets.bottom * zoom)
            webView.bounds.size = CGSize(width: bounds.width / zoom, height: pageHeight / zoom)
            webView.center = CGPoint(x: bounds.midX, y: bounds.minY + pageHeight / 2)
            webView.transform = CGAffineTransform(scaleX: zoom, y: zoom)

            let scroll = webView.scrollView
            let previousInsets = scroll.contentInset
            let contentInsets = UIEdgeInsets(top: insets.top, left: 0, bottom: 0, right: 0)
            guard previousInsets != contentInsets else { return }
            let wasAtTop = abs(scroll.contentOffset.y + previousInsets.top) < 1
            scroll.contentInset = contentInsets
            scroll.verticalScrollIndicatorInsets = contentInsets
            if wasAtTop, previousInsets.top != contentInsets.top, !scroll.isDragging {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -contentInsets.top), animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var tab: BrowserTab?
        weak var view: WKWebView?
        var historyPan: UIPanGestureRecognizer?
        var loadingObservation: NSKeyValueObservation?
        var scrollObservation: NSKeyValueObservation?
        var setBarsHidden: ((Bool) -> Void)?
        private var scrollTravel: CGFloat = 0
        private var transition: UIView?
        private var outgoing: UIView?
        private var incoming: UIView?
        private var direction: CGFloat = 0
        private var navigationCommitted = false
        private var animationFinished = false

        init(tab: BrowserTab) { self.tab = tab }

        func handleScroll(from old: CGFloat, to new: CGFloat) {
            guard let scroll = view?.scrollView, scroll.isDragging else {
                scrollTravel = 0
                return
            }
            let top = -scroll.adjustedContentInset.top
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            if new <= top + 4 {
                scrollTravel = 0
                setBarsHidden?(false)
                return
            }
            guard new <= bottom, bottom > top + 28 else { return }
            let delta = new - old
            scrollTravel = (scrollTravel.sign == delta.sign ? scrollTravel : 0) + delta
            guard abs(scrollTravel) >= 28 else { return }
            let shouldHide = scrollTravel > 0
            scrollTravel = 0
            setBarsHidden?(shouldHide)
        }

        @objc func refresh(_ control: UIRefreshControl) {
            guard let view, view.url != nil else { control.endRefreshing(); return }
            view.reload()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let position = pan.location(in: view).x
            let velocity = pan.velocity(in: view)
            let horizontal = abs(velocity.x) > abs(velocity.y)
            let back = position <= 36 && velocity.x > 0 && view.canGoBack
            let forward = position >= view.bounds.width - 36 && velocity.x < 0 && view.canGoForward
            return horizontal && (back || forward)
        }

        @objc func edgePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view, let tab else { return }
            let sign: CGFloat = direction != 0 ? direction : (recognizer.location(in: view).x <= 36 ? 1 : -1)
            let distance = max(0, min(view.bounds.width, recognizer.translation(in: view).x * sign))
            switch recognizer.state {
            case .began:
                let item = sign > 0 ? view.backForwardList.backItem : view.backForwardList.forwardItem
                guard let item else { return }
                clearTransition()
                let frame = view.bounds
                let canvas = UIView(frame: frame)
                canvas.backgroundColor = .systemBackground
                canvas.isUserInteractionEnabled = false
                canvas.clipsToBounds = true
                let next = UIImageView(frame: frame)
                next.image = tab.historyPreview(for: item.url)
                next.contentMode = .scaleAspectFill
                next.clipsToBounds = true
                next.backgroundColor = .systemBackground
                canvas.addSubview(next)
                let current: UIView
                if let image = tab.historyPreview(for: view.url) ?? tab.preview {
                    let imageView = UIImageView(image: image)
                    imageView.contentMode = .scaleAspectFill
                    imageView.clipsToBounds = true
                    current = imageView
                } else {
                    current = view.snapshotView(afterScreenUpdates: false) ?? UIView()
                    current.backgroundColor = .systemBackground
                }
                current.frame = frame
                current.layer.shadowColor = UIColor.black.cgColor
                current.layer.shadowOpacity = 0.18
                current.layer.shadowRadius = 8
                canvas.addSubview(current)
                view.addSubview(canvas)
                transition = canvas
                incoming = next
                outgoing = current
                direction = sign
                navigationCommitted = false
                animationFinished = false
                updateTransition(distance: distance, width: frame.width)
            case .changed:
                updateTransition(distance: distance, width: view.bounds.width)
            case .ended:
                guard transition != nil else { return }
                let speed = recognizer.velocity(in: view).x * sign
                let commit = distance > view.bounds.width * 0.3 || speed > 650
                guard commit, (sign > 0 ? view.goBack() : view.goForward()) != nil else {
                    animateTransition(to: 0, commit: false)
                    return
                }
                navigationCommitted = true
                animateTransition(to: view.bounds.width, commit: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.clearTransition() }
            case .cancelled, .failed:
                animateTransition(to: 0, commit: false)
            default:
                break
            }
        }

        private func updateTransition(distance: CGFloat, width: CGFloat) {
            guard width > 0 else { return }
            outgoing?.transform = CGAffineTransform(translationX: distance * direction, y: 0)
            incoming?.transform = CGAffineTransform(translationX: (distance - width) * direction * 0.25, y: 0)
        }

        private func animateTransition(to distance: CGFloat, commit: Bool) {
            guard let view else { clearTransition(); return }
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.updateTransition(distance: distance, width: view.bounds.width)
            } completion: { _ in
                self.animationFinished = true
                if commit { self.finishNavigationIfReady() }
                else { self.clearTransition() }
            }
        }

        func finishNavigationIfReady() {
            guard navigationCommitted, animationFinished, view?.isLoading == false else { return }
            clearTransition()
        }

        func clearTransition() {
            transition?.removeFromSuperview()
            transition = nil
            outgoing = nil
            incoming = nil
            direction = 0
            navigationCommitted = false
            animationFinished = false
        }
    }
}

private struct CookieManagerView: View {
    @Environment(\.dismiss) private var dismiss

    let webView: WKWebView

    @State private var cookies: [HTTPCookie] = []
    @State private var loading = true
    @State private var error: String?

    // For editing/adding cookies
    @State private var editingCookie: EditableCookie?
    @State private var showingAddCookie = false

    private let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt
    }()

    var body: some View {
        NavigationStack {
            Form {
                if loading {
                    ProgressView("Loading cookies...")
                } else if let error {
                    Text(error)
                        .foregroundColor(.red)
                } else {
                    if cookies.isEmpty {
                        Text("No cookies for this site")
                            .foregroundColor(.secondary)
                    } else {
                        List {
                            ForEach(cookies, id: \.self) { cookie in
                                Button(action: {
                                    editingCookie = EditableCookie(from: cookie)
                                }) {
                                    VStack(alignment: .leading) {
                                        Text(cookie.name)
                                            .font(.headline)
                                        Text(cookie.value)
                                            .font(.subheadline)
                                            .foregroundColor(.secondary)
                                        HStack {
                                            Text(cookie.domain)
                                            Text(cookie.path)
                                            if let expires = cookie.expiresDate {
                                                Text("Expires: \(expires, formatter: dateFormatter)")
                                            } else {
                                                Text("Session")
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    }
                                }
                            }
                            .onDelete(perform: deleteCookies)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Manage Cookies")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        showingAddCookie = true
                    }
                }
            }
            .onAppear {
                loadCookies()
            }
            .sheet(item: $editingCookie) { cookie in
                CookieEditView(cookie: cookie) { updatedCookie in
                    saveCookie(updatedCookie)
                    editingCookie = nil
                } onCancel: {
                    editingCookie = nil
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showingAddCookie) {
                CookieAddView { newCookie in
                    saveCookie(newCookie)
                    showingAddCookie = false
                } onCancel: {
                    showingAddCookie = false
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func loadCookies() {
        loading = true
        error = nil
        cookies.removeAll()

        guard let url = webView.url else {
            error = "No URL loaded in the current tab."
            loading = false
            return
        }

        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { allCookies in
            DispatchQueue.main.async {
                self.cookies = allCookies.filter { cookie in
                    self.cookieMatches(url: url, cookie: cookie)
                }
                self.loading = false
            }
        }
    }

    private func cookieMatches(url: URL, cookie: HTTPCookie) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let cookieDomain = cookie.domain.lowercased()

        if cookieDomain.hasPrefix(".") {
            return host == String(cookieDomain.dropFirst()) || host.hasSuffix(cookieDomain)
        } else {
            return host == cookieDomain
        }
    }

    private func deleteCookies(at offsets: IndexSet) {
        for index in offsets {
            let cookie = cookies[index]
            WKWebsiteDataStore.default().httpCookieStore.delete(cookie)
        }
        cookies.remove(atOffsets: offsets)
    }

    private func saveCookie(_ cookie: EditableCookie) {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: cookie.name,
            .value: cookie.value,
            .domain: cookie.domain,
            .path: cookie.path,
            .secure: cookie.secure
        ]
        if let expires = cookie.expiresDate {
            properties[.expires] = expires
        }
        // Removed .httpOnly as HTTPCookiePropertyKey.httpOnly does not exist

        guard let httpCookie = HTTPCookie(properties: properties) else {
            return
        }

        WKWebsiteDataStore.default().httpCookieStore.setCookie(httpCookie) {
            DispatchQueue.main.async {
                loadCookies()
            }
        }
    }
}

private struct EditableCookie: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var value: String
    var domain: String
    var path: String
    var expiresDate: Date?
    var secure: Bool = false
    var httpOnly: Bool = false // kept for UI but not saved as property

    init(name: String, value: String, domain: String, path: String, expiresDate: Date?, secure: Bool = false, httpOnly: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresDate = expiresDate
        self.secure = secure
        self.httpOnly = httpOnly
    }

    init(from cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path
        self.expiresDate = cookie.expiresDate
        self.secure = cookie.isSecure
        self.httpOnly = cookie.isHTTPOnly
    }
}

private struct CookieEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State var cookie: EditableCookie
    var onSave: (EditableCookie) -> Void
    var onCancel: () -> Void

    @State private var expiresInFuture: Bool

    private let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt
    }()

    init(cookie: EditableCookie, onSave: @escaping (EditableCookie) -> Void, onCancel: @escaping () -> Void) {
        self._cookie = State(initialValue: cookie)
        self.onSave = onSave
        self.onCancel = onCancel
        self._expiresInFuture = State(initialValue: cookie.expiresDate != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Cookie Info") {
                    TextField("Name", text: $cookie.name)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Value", text: $cookie.value)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Domain", text: $cookie.domain)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Path", text: $cookie.path)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                }
                Section("Options") {
                    Toggle("Secure", isOn: $cookie.secure)
                    Toggle("HTTP Only", isOn: $cookie.httpOnly)
                }
                Section("Expiration") {
                    Toggle("Set Expiration", isOn: $expiresInFuture.animation())
                    if expiresInFuture {
                        DatePicker("Expires", selection: Binding<Date>(
                            get: {
                                cookie.expiresDate ?? Date().addingTimeInterval(86400)
                            },
                            set: {
                                cookie.expiresDate = $0
                            }),
                                   displayedComponents: [.date, .hourAndMinute])
                    } else {
                        Text("Session cookie (no expiration)")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Edit Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !expiresInFuture {
                            cookie.expiresDate = nil
                        }
                        onSave(cookie)
                        dismiss()
                    }
                    .disabled(cookie.name.isEmpty || cookie.domain.isEmpty || cookie.path.isEmpty)
                }
            }
        }
    }
}

private struct CookieAddView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var cookie = EditableCookie(name: "", value: "", domain: "", path: "/", expiresDate: nil)
    @State private var expiresInFuture = false

    var onSave: (EditableCookie) -> Void
    var onCancel: () -> Void

    private let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt
    }()

    var body: some View {
        NavigationStack {
            Form {
                Section("Cookie Info") {
                    TextField("Name", text: $cookie.name)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Value", text: $cookie.value)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Domain", text: $cookie.domain)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("Path", text: $cookie.path)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                }
                Section("Options") {
                    Toggle("Secure", isOn: $cookie.secure)
                    Toggle("HTTP Only", isOn: $cookie.httpOnly)
                }
                Section("Expiration") {
                    Toggle("Set Expiration", isOn: $expiresInFuture.animation())
                    if expiresInFuture {
                        DatePicker("Expires", selection: Binding<Date>(
                            get: {
                                cookie.expiresDate ?? Date().addingTimeInterval(86400)
                            },
                            set: {
                                cookie.expiresDate = $0
                            }),
                                   displayedComponents: [.date, .hourAndMinute])
                    } else {
                        Text("Session cookie (no expiration)")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Add Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if !expiresInFuture {
                            cookie.expiresDate = nil
                        }
                        onSave(cookie)
                        dismiss()
                    }
                    .disabled(cookie.name.isEmpty || cookie.domain.isEmpty || cookie.path.isEmpty)
                }
            }
        }
    }
}

// Other structs and extensions remain unchanged...


/// Row-local work is cancelled when the media sheet disappears; only small images are cached.
#if DEVTOOLS_INTERNAL_FEATURES
private struct DetectedMediaRow: View {

    let source: PageMedia
    let webView: WKWebView
    @State private var thumbnail: UIImage?
    @State private var resolution = "Checking resolution…"
    @State private var loading = true
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.12))
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit()
                } else if loading {
                    ProgressView()
                } else {
                    Image(systemName: "video").foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(thumbnail == nil ? "Preview unavailable" : "Video preview")
            VStack(alignment: .leading, spacing: 4) {
                Text(source.hls ? "HLS playlist (.m3u8)" : "Video resource")
                Text(resolution).font(.caption).foregroundStyle(.secondary)
                if let duration = source.durationHint, duration.isFinite, duration > 0 {
                    Text("\(Int(duration)) seconds").font(.caption)
                }
                Text(URL(string: source.url)?.host ?? "Media").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: source.url) { await loadPreview() }
    }

    @MainActor
    private func loadPreview() async {
        loading = true
        resolution = "Checking resolution…"
        thumbnail = Self.images.object(forKey: source.id as NSString)
        defer { loading = false }
        guard let url = URL(string: source.url), ["http", "https"].contains(url.scheme ?? ""),
              let page = URL(string: source.page) else { resolution = "Resolution unavailable"; return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard !Task.isCancelled else { return }
        let userAgent = webView.customUserAgent
        var previewURL = url
        // A master playlist can advertise several resolutions. Show all of them before selection.
        if source.hls {
            let http = MediaHTTP(page: page, cookies: cookies, userAgent: userAgent)
            defer { http.close() }
            if let playlist = try? await http.playlist(url) {
                let variants = playlist.variants.sorted { $0.height > $1.height }
                let sizes = Set(variants.filter { $0.width > 0 && $0.height > 0 }.map { "\($0.width)×\($0.height)" })
                if !sizes.isEmpty {
                    resolution = variants.map { "\($0.width)×\($0.height)" }
                        .filter { sizes.contains($0) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
                }
                previewURL = variants.first?.url ?? url
            }
        }
        guard !Task.isCancelled else { return }
        let asset = AVURLAsset(url: previewURL, options: [AVURLAssetHTTPCookiesKey: cookies])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 288, height: 162)
        // A bounded lifetime also covers servers which accept a connection but never serve media.
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { generator.cancelAllCGImageGeneration(); asset.cancelLoading() }
        }
        defer { timeout.cancel() }
        await withTaskCancellationHandler {
            if resolution == "Checking resolution…",
               let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let display = size.applying(transform)
                if display.width.isFinite && display.height.isFinite && abs(display.width) > 0 && abs(display.height) > 0 {
                    resolution = "\(Int(abs(display.width)))×\(Int(abs(display.height)))"
                }
            }
            if resolution == "Checking resolution…" { resolution = "Resolution unavailable" }
            guard thumbnail == nil, !Task.isCancelled else { return }
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let seconds = duration.isFinite && duration > 0 ? min(30, duration * 0.1) : 0
            for time in [seconds, 0] {
                guard !Task.isCancelled else { return }
                if let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) {
                    let image = UIImage(cgImage: frame.image)
                    thumbnail = image
                    Self.images.setObject(image, forKey: source.id as NSString, cost: frame.image.bytesPerRow * frame.image.height)
                    break
                }
            }
            // Many HLS streams have no I-frame playlist for AVAssetImageGenerator.
            // Decode a muted opening frame instead, without adding a visible player.
            if thumbnail == nil, source.hls, !Task.isCancelled {
                let item = AVPlayerItem(asset: asset)
                let attributes = CVPixelBuffer.Attributes(rawAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ])
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
                item.add(output)
                let player = AVPlayer(playerItem: item)
                player.isMuted = true
                player.play()
                defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
                for _ in 0..<80 {
                    guard !Task.isCancelled else { return }
                    let result = output.pixelBufferAndDisplayTime(forItemTime: item.currentTime())
                    if let buffer = result.pixelBuffer {
                        let frame = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
                        let scale = min(288 / frame.extent.width, 162 / frame.extent.height, 1)
                        let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        if let cgImage = CIContext().createCGImage(small, from: small.extent) {
                            let image = UIImage(cgImage: cgImage)
                            thumbnail = image
                            Self.images.setObject(image, forKey: source.id as NSString, cost: cgImage.bytesPerRow * cgImage.height)
                            if resolution == "Resolution unavailable" {
                                let size = item.presentationSize
                                if size.width > 0 && size.height > 0 {
                                    resolution = "\(Int(size.width))×\(Int(size.height))"
                                }
                            }
                            break
                        }
                    }
                    if item.status == .failed { break }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
            asset.cancelLoading()
        }
    }
}

#endif


private struct BrowserProcessRecovery: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if tab.contentProcessTerminated {
            VStack(spacing: 16) {
                Label("This webpage stopped", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text("Reload to restore the page. Unsaved webpage changes may be lost.")
                    .multilineTextAlignment(.center)
                Button("Reload page") { tab.reloadAfterTermination() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding()
        }
    }
}
