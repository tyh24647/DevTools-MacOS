import Foundation
import CryptoKit
import Combine
import JavaScriptCore

struct UserPlugin: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var kind: String
    var source: String
    var enabled = false
    var folder = ""
    var tags = ""
    var website: String? = nil
}

#if DEVTOOLS_INTERNAL_FEATURES
@MainActor
final class PluginLibrary: ObservableObject {
    @Published private(set) var rows: [UserPlugin] = []
    @Published var error: String?
    private let file: URL

    init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("plugins-v2.json")
        #if DEVTOOLS_INTERNAL_FEATURES
        guard ReleaseFeatures.experimentalTools else { return }
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                rows = try JSONDecoder().decode([UserPlugin].self, from: Data(contentsOf: file))
                guard rows.count <= 20, rows.allSatisfy({ $0.source.utf8.count <= 256 * 1024 }) else {
                    throw MediaFailure.invalid("Stored scripts exceed their limits.")
                }
            } catch {
                self.error = "Scripts could not be read. No stored code will run: \(error.localizedDescription)"
                rows = []
            }
        } else if let url = Bundle.main.url(forResource: "BrowserResources", withExtension: nil)?.appendingPathComponent("css-editor-plugin.js"),
                  let css = try? String(contentsOf: url, encoding: .utf8) {
            rows = [UserPlugin(name: "Page CSS editor", kind: "eruda", source: css, enabled: true, tags: "CSS")]
        }
        // Update only the unmodified bundled CSS editor; preserve user-edited plugins.
        if let url = Bundle.main.url(forResource: "BrowserResources", withExtension: nil)?.appendingPathComponent("css-editor-plugin.js"),
           let css = try? String(contentsOf: url, encoding: .utf8) {
            let legacy = css.replacingOccurrences(of: "\n    root.style.cssText += \";height:100%;overflow:auto;color-scheme:light dark;background:Canvas;color:CanvasText;box-sizing:border-box\";\n    element.hide();", with: "")
            var updated = rows
            var changed = false
            for index in updated.indices where updated[index].kind == "eruda" && updated[index].name == "Page CSS editor" && (updated[index].source == legacy || ["4b4ff037a9bfeab2d36903cd0496f8ed285268eb2ca71caf2a4bf67901ee6a93", "d2269a1e931bb8cccbb46b1e2a796498e6cb717c708c6caf9b56f24627b8a67d"].contains(SHA256.hash(data: Data(updated[index].source.utf8)).map { String(format: "%02x", $0) }.joined())) {
                updated[index].source = css
                changed = true
            }
            if changed {
                do { try write(updated) }
                catch { self.error = "The bundled CSS editor could not be updated: \(error.localizedDescription)" }
            }
        }
        #endif
    }

    #if DEVTOOLS_INTERNAL_FEATURES
    func save(_ row: UserPlugin) throws {
        guard row.source.utf8.count <= 256 * 1024, !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MediaFailure.invalid("Name the script and keep its source below 256 KB.")
        }
        var next = rows
        if let index = next.firstIndex(where: { $0.id == row.id }) {
            var edited = row
            if edited.source != next[index].source || edited.kind != next[index].kind {
                edited.enabled = false
            }
            next[index] = edited
        } else {
            guard next.count < 20 else {
                throw MediaFailure.invalid("The script library supports up to 20 scripts.")
            }
            next.append(row)
        }
        try write(next)
    }

    func enable(_ id: String, value: Bool) throws {
        var next = rows
        guard let index = next.firstIndex(where: { $0.id == id }) else {
            return
        }
        if value {
            try validate(next[index])
        }
        next[index].enabled = value
        try write(next)
    }

    func delete(_ id: String) throws {
        try write(rows.filter { $0.id != id })
    }

    /// Compile without executing user source. Metadata validation is the same bounded
    /// userscript implementation shipped by the Android app; unsupported grants fail.
    func validate(_ row: UserPlugin) throws {
        guard row.source.utf8.count <= 256 * 1024 else {
            throw MediaFailure.invalid("Script exceeds 256 KB.")
        }
        let context = JSContext()!
        if row.kind == "userscript" {
            let url = Bundle.main.url(forResource: "BrowserResources", withExtension: nil)!.appendingPathComponent("userscripts.js")
            context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
            context.evaluateScript("__DTUserscripts.metadata(\(Self.json(row.source)))")
            if let exception = context.exception {
                throw MediaFailure.invalid(exception.toString() ?? "Invalid script")
            }
        }
        context.evaluateScript("new Function(\(Self.json(row.source)))")
        if let exception = context.exception {
            throw MediaFailure.invalid(exception.toString() ?? "Invalid script")
        }
    }

    private func write(_ next: [UserPlugin]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        rows = next
        error = nil
    }

    #endif
    static func json(_ value: Any) -> String {
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        return String(data: data, encoding: .utf8)!
    }
}

#else
/// The distribution library never reads the legacy plugin store or registers a native bridge.
@MainActor
final class PluginLibrary: ObservableObject {
    @Published private(set) var rows: [UserPlugin] = []
    @Published var error: String?
    @Published var pendingImportURL: String?
    private let file: URL
    static let maximumBytes = 256 * 1024

    init(directory: URL? = nil) {
        file = (directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("page-tools-v1.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let data = try Data(contentsOf: file)
            guard data.count <= 8 * 1024 * 1024 else { throw failure("Script library is too large.") }
            let stored = try JSONDecoder().decode([UserPlugin].self, from: data)
            guard stored.count <= 20, Set(stored.map(\.id)).count == stored.count else {
                throw failure("Invalid script library.")
            }
            for row in stored { try validate(row) }
            rows = stored
        } catch { self.error = "No stored scripts will run: \(error.localizedDescription)" }
    }

    static func origin(_ input: String) -> String? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.port = url.port == 443 ? nil : url.port
        return parts.string
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "PageTools", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func validate(_ row: UserPlugin) throws {
        guard !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              row.name.utf8.count <= 160, !row.source.isEmpty,
              row.source.utf8.count <= Self.maximumBytes,
              ["userscript", "css"].contains(row.kind),
              let site = row.website, Self.origin(site) == site else {
            throw failure("Name the script, choose JavaScript or CSS, and approve one HTTPS website. Source must be nonempty and at most 256 KB.")
        }
        if row.kind == "userscript" {
            // Metadata is descriptive; the separately approved exact origin is authoritative.
            for line in row.source.components(separatedBy: .newlines) {
                let text = line.trimmingCharacters(in: .whitespaces)
                guard text.hasPrefix("//") else { continue }
                let metadata = text.dropFirst(2).trimmingCharacters(in: .whitespaces)
                guard metadata.hasPrefix("@") else { continue }
                let fields = metadata.split(whereSeparator: { $0.isWhitespace })
                let key = String(fields.first ?? "")
                if ["@require", "@resource", "@connect", "@updateURL", "@downloadURL", "@webRequest", "@sandbox", "@run-in"].contains(key) {
                    throw failure("\(key) is not supported. Import self-contained source; updates are manual.")
                }
                if key == "@grant", fields.count != 2 || fields.last != "none" {
                    throw failure("Only @grant none is supported. Native and GM APIs are unavailable.")
                }
                if key == "@run-at", fields.last != "document-end" {
                    throw failure("This version runs scripts at document-end only.")
                }
            }
            guard let context = JSContext() else { throw failure("JavaScript validation is unavailable.") }
            context.evaluateScript("new Function(\(Self.json(row.source)))")
            if let exception = context.exception { throw failure(exception.toString() ?? "Invalid JavaScript.") }
        } else if row.source.range(of: "@import", options: .caseInsensitive) != nil {
            throw failure("CSS @import is unsupported. Import self-contained CSS.")
        }
    }

    func save(_ row: UserPlugin) throws {
        var saved = row
        saved.website = Self.origin(row.website ?? "")
        saved.enabled = false
        try validate(saved)
        var next = rows
        if let index = next.firstIndex(where: { $0.id == saved.id }) { next[index] = saved }
        else {
            guard next.count < 20 else { throw failure("The library supports up to 20 scripts.") }
            next.append(saved)
        }
        try write(next)
    }

    func enable(_ id: String, value: Bool) throws {
        var next = rows
        guard let index = next.firstIndex(where: { $0.id == id }) else { return }
        if value { try validate(next[index]) }
        next[index].enabled = value
        try write(next)
    }

    func disableAll() throws {
        try write(rows.map { row in var copy = row; copy.enabled = false; return copy })
    }

    func delete(_ id: String) throws { try write(rows.filter { $0.id != id }) }

    private func write(_ next: [UserPlugin]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        rows = next
        error = nil
    }

    static func json(_ value: Any) -> String {
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        return String(data: data, encoding: .utf8)!
    }
}

/// No browser cookies, persistent cache, or redirects are used when importing source.
final class PageToolImport: NSObject, URLSessionTaskDelegate {
    private let sessionConfiguration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        sessionConfiguration = configuration
        super.init()
    }

    /// A URL-scheme handoff selects the import review UI; it never downloads or enables code.
    static func sourceURL(from link: URL) -> String? {
        guard link.absoluteString.utf8.count <= 8192,
              link.scheme?.lowercased() == "devtools", link.host?.lowercased() == "import",
              link.user == nil, link.password == nil, link.port == nil,
              ["", "/"].contains(link.path), link.fragment == nil,
              let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.count == 1,
              items[0].name == "url", let text = items[0].value,
              let source = URL(string: text), source.scheme?.lowercased() == "https",
              let host = source.host, !host.isEmpty, source.user == nil, source.password == nil else { return nil }
        return source.absoluteString
    }

    static func readSourceFile(_ url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw NSError(domain: "PageTools", code: 5, userInfo: [NSLocalizedDescriptionKey: "Choose a JavaScript or CSS text file."])
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maximum = 256 * 1024
        var data = Data()
        while data.count <= maximum {
            let chunk = try handle.read(upToCount: min(16 * 1024, maximum + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= maximum, let source = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "PageTools", code: 6, userInfo: [NSLocalizedDescriptionKey: "Import UTF-8 source up to 256 KB."])
        }
        return source
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func read(_ text: String) async throws -> String {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            throw NSError(domain: "PageTools", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter a direct HTTPS source URL without credentials."])
        }
        let configuration = sessionConfiguration.copy() as! URLSessionConfiguration
        configuration.httpAdditionalHeaders = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= 256 * 1024 else {
            throw NSError(domain: "PageTools", code: 2, userInfo: [NSLocalizedDescriptionKey: "Use a direct source URL (no redirects), up to 256 KB."])
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 256 * 1024 else {
                throw NSError(domain: "PageTools", code: 3, userInfo: [NSLocalizedDescriptionKey: "Source exceeds 256 KB."])
            }
            data.append(byte)
        }
        guard let source = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "PageTools", code: 4, userInfo: [NSLocalizedDescriptionKey: "Source must be UTF-8 text."])
        }
        return source
    }
}
#endif
