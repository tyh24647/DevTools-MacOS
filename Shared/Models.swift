import Foundation
import UIKit

/// Rules are persisted once in the App Group and shared by the app and all seven extensions.
enum ListKind: String, Codable, CaseIterable, Identifiable {
    case allow
    case block

    var id: String {
        rawValue
    }

    var title: String {
        self == .allow ? "AllowList" : "Blacklist"
    }
}

enum RuleKind: String, Codable, CaseIterable, Identifiable {
    case domain
    case url
    case wildcard
    case regex

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .domain:
            return "Domain & subdomains"
        case .url:
            return "Exact URL"
        case .wildcard:
            return "Wildcard"
        case .regex:
            return "Regular expression"
        }
    }
}

struct SiteRule: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var kind: RuleKind = .domain
    var pattern: String
    var enabled = true
}

struct RuleList: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var kind: ListKind
    var selected = true
    var rules: [SiteRule] = []
}

struct ConsoleOptions: Codable, Equatable {
    var displaySize = 55.0
    var transparency = 0.98
    var theme = "Material Palenight"
    var rememberPosition = true
    var positionX = 263.807642
    var positionY = 0.0
    var backend = "eruda"
    var vueAdapter = "modern"
    var vue = true
    var resourceTiming = true
    var code = true
    var dom = true
    var fps = false
    var timing = true
    var features = false
}

/// Cached only from verified StoreKit transactions; never accepted from JavaScript messages.
struct EntitlementSnapshot: Codable, Equatable {
    // Persisted properties
    var lifetime: Bool
    var subscriptionExpiresAt: Double?
    var verifiedAt: Double?

    // Derived, not persisted
    var isPro: Bool {
        #if DEVTOOLS_INTERNAL_PRO
        // This override belongs to the internal binary only. Never persist a fake purchase:
        // installing a normal build must immediately restore StoreKit entitlement checks.
        return true
        #else
        verifiedAt != nil && (lifetime || (subscriptionExpiresAt ?? 0) > Date().timeIntervalSince1970)
        #endif
    }

    /*
    // Stable default initializer (no UIKit dependencies)
    init(lifetime: Bool = false, subscriptionExpiresAt: Double? = nil, verifiedAt: Double? = nil) {
        self.lifetime = lifetime
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.verifiedAt = verifiedAt
    }
     */
    
    // Stable default initializer (no UIKit dependencies)
    init(lifetime: Bool = false, subscriptionExpiresAt: Double? = nil, verifiedAt: Double? = nil) {
        self.lifetime = lifetime
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.verifiedAt = verifiedAt
    }
    

    // Codable
    private enum CodingKeys: String, CodingKey {
        case lifetime
        case subscriptionExpiresAt
        case verifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.lifetime = try c.decodeIfPresent(Bool.self, forKey: .lifetime) ?? false
        self.subscriptionExpiresAt = try c.decodeIfPresent(Double.self, forKey: .subscriptionExpiresAt)
        self.verifiedAt = try c.decodeIfPresent(Double.self, forKey: .verifiedAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lifetime, forKey: .lifetime)
        try c.encodeIfPresent(subscriptionExpiresAt, forKey: .subscriptionExpiresAt)
        try c.encodeIfPresent(verifiedAt, forKey: .verifiedAt)
    }
}

struct PageCommand: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var url: String
    var action: String
    var createdAt = Date().timeIntervalSince1970
}

/// A page-scoped receipt, not a file URL. Only the containing app resolves saved paths.
struct SafariMediaReceipt: Codable {
    var id: UUID
    var page: String
    var resource: String
    var state: String
    var progress: Double?
    var live = false
    var finished = false
    var error: String?
    var relativeFile: String?
    var updatedAt = Date()
}

enum ReleaseFeatures {
    #if DEVTOOLS_INTERNAL_FEATURES
    static let experimentalTools = true
    #else
    static let experimentalTools = false
    #endif
}

struct AppConfiguration: Codable, Equatable {
    var consoleTourCompleted: Bool?
    var videoDownloadTourCompleted: Bool?
    var safariConsoleEnabled: Bool?
    var videoDownloaderEnabled: Bool?
    var showsSafariConsole: Bool {
        get { safariConsoleEnabled ?? true }
        set { safariConsoleEnabled = newValue }
    }
    var showsVideoDownloader: Bool {
        get { ReleaseFeatures.experimentalTools && (videoDownloaderEnabled ?? true) }
        set { videoDownloaderEnabled = newValue }
    }
    var schema = 1
    var revision = UUID().uuidString
    var enabled = true
    var runEverywhere = true
    var automaticallyInstallUpdates = true
    var appearance = "system"
    var accent = "blue"
    var console = ConsoleOptions()
    var entitlement = EntitlementSnapshot()
    var lists: [RuleList] = [
        RuleList(id: "default-allow", name: "My development sites", kind: .allow),
        RuleList(id: "default-block", name: "Excluded sites", kind: .block)
    ]
    var commands: [PageCommand] = []

    mutating func reconcileFeatureSelection(wasEnabled: Bool) {
        guard enabled, !showsSafariConsole, !showsVideoDownloader else { return }
        if wasEnabled {
            enabled = false
        } else {
            showsSafariConsole = true
            showsVideoDownloader = true
        }
    }

    /// JavaScript receives only settings it needs; it cannot replace this configuration.
    func bridgeObject() throws -> [String: Any] {
        let data = try JSONEncoder().encode(self)
        var object = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        object["pro"] = entitlement.isPro
        object["videoDownloaderEnabled"] = showsVideoDownloader
        object["experimentalToolsAvailable"] = ReleaseFeatures.experimentalTools
        object.removeValue(forKey: "entitlement")
        object.removeValue(forKey: "commands")
        return object
    }
}

struct ToolAsset: Codable, Identifiable {
    var id: String
    var package: String
    var version: String
    var path: String
    var file: String
    var global: String
    var sha256: String
    var license: String
}

struct ToolCatalog: Codable {
    var generatedAt: String
    var assets: [ToolAsset]

    static func bundled() throws -> ToolCatalog {
        guard let url = Bundle.main.url(forResource: "tool-catalog", withExtension: "json") else {
            throw StorageError.missingResource("tool-catalog.json")
        }
        return try JSONDecoder().decode(ToolCatalog.self, from: Data(contentsOf: url))
    }
}

enum StorageError: LocalizedError {
    case missingAppGroup
    case missingResource(String)
    case invalidInput(String)
    case fileLock

    var errorDescription: String? {
        switch self {
        case .missingAppGroup:
            return "The shared App Group is unavailable. Check signing and the App Group entitlement for every target."
        case .missingResource(let name):
            return "A bundled resource is missing: \(name)."
        case .invalidInput(let message):
            return message
        case .fileLock:
            return "Could not lock the shared settings file. Try again."
        }
    }
}
