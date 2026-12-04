import Foundation
import Darwin

/// Serializes read/modify/write operations across the containing app and extension processes.
/// Atomic replacement prevents readers from observing a partly written configuration.
@MainActor
final class SharedStore {
    static let shared = SharedStore()
    private let lock = NSRecursiveLock()

    static var groupIdentifier: String {
        Bundle.main.object(forInfoDictionaryKey: "DevToolsAppGroup") as? String ?? "group.com.tyh24647.DevTools"
    }

    func directory() throws -> URL {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.groupIdentifier) else {
            throw StorageError.missingAppGroup
        }
        return url
    }

    func read() throws -> AppConfiguration {
        try coordinated {
            try readUnlocked()
        }
    }

    @discardableResult
    func update(_ mutation: (inout AppConfiguration) throws -> Void) throws -> AppConfiguration {
        try coordinated {
            var value = try readUnlocked()
            let wasEnabled = value.enabled
            try mutation(&value)
            value.reconcileFeatureSelection(wasEnabled: wasEnabled)
            value.commands.removeAll {
                Date().timeIntervalSince1970 - $0.createdAt > 120
            }
            value.revision = UUID().uuidString
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let url = try directory().appendingPathComponent("configuration.json")
            try encoder.encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return value
        }
    }

    func command(id: String, url: String) throws -> PageCommand? {
        let snapshot = try read()
        return snapshot.commands.last {
            $0.id == id && $0.url == url && Date().timeIntervalSince1970 - $0.createdAt < 120
        }
    }

    private func readUnlocked() throws -> AppConfiguration {
        let url = try directory().appendingPathComponent("configuration.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AppConfiguration()
        }
        // A corrupt file must produce an error, not silently restore "run everywhere".
        return try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
    }

    private func coordinated<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer {
            lock.unlock()
        }
        let lockURL = try directory().appendingPathComponent("configuration.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw StorageError.fileLock
        }
        defer {
            close(descriptor)
        }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw StorageError.fileLock
        }
        defer {
            flock(descriptor, LOCK_UN)
        }
        return try body()
    }
}

#if DEVTOOLS_INTERNAL_FEATURES
@MainActor
enum SafariMediaBridge {
    private static func directory() throws -> URL {
        let folder = try SharedStore.shared.directory().appendingPathComponent("Safari Media Status", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func read(_ id: UUID) throws -> SafariMediaReceipt? {
        let file = try directory().appendingPathComponent(id.uuidString + ".json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 16384 else { return nil }
        let receipt = try JSONDecoder().decode(SafariMediaReceipt.self, from: Data(contentsOf: file))
        guard receipt.id == id, Date().timeIntervalSince(receipt.updatedAt) < 86400 else { return nil }
        return receipt
    }

    static func write(_ value: SafariMediaReceipt) throws {
        if !value.finished, let previous = try read(value.id), previous.state == value.state,
           Date().timeIntervalSince(previous.updatedAt) < 0.75 { return }
        let folder = try directory()
        let file = folder.appendingPathComponent(value.id.uuidString + ".json")
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // Keep only recent, bounded receipts; no media contents or cookies are shared.
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for old in files.dropFirst(100) { try? FileManager.default.removeItem(at: old) }
    }
}


#endif

