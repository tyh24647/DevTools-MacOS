import Foundation
@main struct Checks {
 @MainActor static func main() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = PluginLibrary(directory: directory)
    let session = PluginTestSession()
    let row = UserPlugin(name: "Sample", kind: "userscript", source: "document.body.dataset.test = 'yes';", website: "https://example.com")
    try session.begin(row, library: library)
    precondition(library.rows.isEmpty, "Testing must not write to the library")
    precondition(!session.ran && !session.confirmed)
    session.save(library: library)
    precondition(library.rows.isEmpty, "Save must require test and confirmation")
    session.cancel()
    precondition(library.rows.isEmpty && session.candidate == nil)
    try session.begin(row, library: library)
    session.ran = true; session.confirmed = true
    session.save(library: library)
    precondition(session.candidate == nil && library.rows.count == 1 && !library.rows[0].enabled)
    var edited = row; edited.source = "document.title = 'edited';"
    try session.begin(edited, library: library)
    session.cancel()
    precondition(library.rows[0].source == row.source, "Cancel must preserve installed source")
    var invalid = row; invalid.source = "const = ;"
    do { try session.begin(invalid, library: library); preconditionFailure("Invalid source accepted") } catch { }
    print("Plugin session checks passed: no writes before Save; confirmation required; saved disabled; cancel preserves source; invalid source rejected.")
 }
}
