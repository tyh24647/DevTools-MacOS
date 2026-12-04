import Foundation

/// A disposable in-process HTTPS transport fixture. No real website or trust settings are changed.
final class ImportFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "page-tools-tests.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        let path = url.path
        if path == "/redirect" {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location":"https://page-tools-tests.invalid/valid"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string:"https://page-tools-tests.invalid/valid")!), redirectResponse:response)
            return
        }
        let source: Data
        switch path {
        case "/invalid-utf8": source = Data([0xff, 0xfe, 0xff])
        case "/too-large", "/declared-large": source = Data(repeating: 97, count: 256 * 1024 + 1)
        case "/at-limit": source = Data(repeating: 97, count: 256 * 1024)
        default: source = Data("console.log('import fixture');".utf8)
        }
        var headers = ["Content-Type":"text/javascript; charset=utf-8"]
        if path == "/declared-large" { headers["Content-Length"] = String(source.count) }
        let response = HTTPURLResponse(url: url, statusCode: path == "/missing" ? 404 : 200, httpVersion:"HTTP/1.1", headerFields:headers)!
        client?.urlProtocol(self, didReceive:response, cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self, didLoad:source)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@main
struct PageToolImportChecks {
    @MainActor static func main() async throws {
        let direct = URL(string:"devtools://import?url=https%3A%2F%2Fexample.com%2Ftool.user.js")!
        precondition(PageToolImport.sourceURL(from:direct) == "https://example.com/tool.user.js")
        for link in ["devtools://import?url=http%3A%2F%2Fexample.com%2Fa.js", "devtools://import?url=file%3A%2F%2F%2Ftmp%2Fa.js",
                     "devtools://import?url=https%3A%2F%2Fu%3Ap%40example.com%2Fa.js", "devtools://download?url=https%3A%2F%2Fexample.com",
                     "devtools://import?url=https%3A%2F%2Fexample.com&url=https%3A%2F%2Fevil.test", "devtools://import/path?url=https%3A%2F%2Fexample.com"] {
            precondition(PageToolImport.sourceURL(from:URL(string:link)!) == nil)
        }
        print("Passed import deep-link validation: only unambiguous credential-free HTTPS source handoffs accepted.")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImportFixtureProtocol.self]
        let importer = PageToolImport(configuration: configuration)
        let source = try await importer.read("https://page-tools-tests.invalid/valid")
        precondition(source == "console.log('import fixture');")
        let limit = try await importer.read("https://page-tools-tests.invalid/at-limit")
        precondition(limit.utf8.count == 256 * 1024)
        for input in ["http://page-tools-tests.invalid/valid", "file:///tmp/source.js", "https://name:secret@page-tools-tests.invalid/valid",
                      "https://page-tools-tests.invalid/redirect", "https://page-tools-tests.invalid/too-large",
                      "https://page-tools-tests.invalid/declared-large", "https://page-tools-tests.invalid/invalid-utf8", "https://page-tools-tests.invalid/missing"] {
            do { _ = try await importer.read(input); fatalError("Importer accepted a rejected fixture") }
            catch { }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for name in ["fixture.user.js", "fixture.css"] {
            let file = directory.appendingPathComponent(name)
            try Data(source.utf8).write(to:file)
            let read = try PageToolImport.readSourceFile(file)
            precondition(read == source)
        }
        let exactFile = directory.appendingPathComponent("limit.js")
        try Data(repeating:97,count:256 * 1024).write(to:exactFile)
        let exactSource = try PageToolImport.readSourceFile(exactFile)
        precondition(exactSource.utf8.count == 256 * 1024)
        let oversizedFile = directory.appendingPathComponent("large.js")
        try Data(repeating:97,count:256 * 1024 + 1).write(to:oversizedFile)
        let invalidFile = directory.appendingPathComponent("invalid.js")
        try Data([0xff,0xfe]).write(to:invalidFile)
        for file in [oversizedFile,invalidFile,directory,directory.appendingPathComponent("missing.js")] {
            do { _ = try PageToolImport.readSourceFile(file); fatalError("File import accepted invalid input") }
            catch { }
        }
        print("Passed local-file import checks: JS/CSS and exact size limit accepted; oversized, non-UTF-8, missing files and directories rejected.")
        let library = PluginLibrary(directory:directory)
        let row = UserPlugin(name:"Imported source",kind:"userscript",source:source,enabled:true,website:"https://example.com")
        try library.save(row)
        precondition(library.rows.count == 1 && !library.rows[0].enabled)
        print("Passed HTTPS import checks: valid source and exact size limit accepted; redirects, streamed/declared oversize, invalid UTF-8, HTTP/file/credential URLs and non-200 responses rejected; imported source saved disabled.")
    }
}
