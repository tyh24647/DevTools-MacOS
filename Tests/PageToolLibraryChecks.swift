import Foundation

@main
struct PageToolLibraryChecks {
    @MainActor static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = UserPlugin(name: "Legacy", kind: "eruda", source: "throw 'legacy';", enabled: true)
        try JSONEncoder().encode([legacy]).write(to: directory.appendingPathComponent("plugins-v2.json"))
        let library = PluginLibrary(directory: directory)
        precondition(library.rows.isEmpty, "Must not migrate executable legacy plugins")
        var row = UserPlugin(name: "Inspect", kind: "userscript", source: "console.log(document.title);", enabled: true, website: "https://EXAMPLE.com:443/path")
        try library.save(row)
        precondition(library.rows[0].website == "https://example.com")
        precondition(!library.rows[0].enabled, "Imports must be disabled")
        try library.enable(row.id, value: true)
        precondition(library.rows[0].enabled)
        row = library.rows[0]; row.source += "\nconsole.log('changed');"
        try library.save(row)
        precondition(!library.rows[0].enabled, "Edits revoke approval")
        try library.enable(row.id, value: true)
        row = library.rows[0]; row.website = "https://other.test"
        try library.save(row)
        precondition(!library.rows[0].enabled, "Permission changes revoke approval")
        for source in ["// @require https://evil.test/a.js\nvoid 0;", "// @grant GM_download\nvoid 0;", "function {", String(repeating: "x", count: 256*1024+1)] {
            row.source = source
            do { try library.save(row); fatalError("Invalid source accepted") } catch { }
        }
        row.source = "void 0;"; row.website = "http://example.com"
        do { try library.save(row); fatalError("HTTP permission accepted") } catch { }
        row.website = "https://user:pass@example.com"
        do { try library.save(row); fatalError("Credential URL accepted") } catch { }
        try library.disableAll()
        precondition(!library.rows.contains(where: \.enabled))
        let restored = PluginLibrary(directory: directory)
        precondition(restored.rows == library.rows, "Atomic store round-trip")
        try library.delete(row.id)
        precondition(library.rows.isEmpty)
        try Data("broken json".utf8).write(to: directory.appendingPathComponent("page-tools-v1.json"))
        let broken = PluginLibrary(directory: directory)
        precondition(broken.rows.isEmpty && broken.error != nil, "Corrupt store fails closed")
        print("Passed script library checks: legacy isolation, import/edit/permission approval, validation, disable-all, persistence and corrupt-store handling.")
    }
}
