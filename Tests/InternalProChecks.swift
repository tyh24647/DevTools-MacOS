import Foundation

@main
struct InternalProChecks {
    static func main() throws {
        let fresh = AppConfiguration()
        precondition(fresh.entitlement.isPro)
        precondition(!fresh.entitlement.lifetime)
        precondition(fresh.entitlement.verifiedAt == nil)
        precondition(ReleaseFeatures.experimentalTools)
        let bridge = try fresh.bridgeObject()
        precondition(bridge["pro"] as? Bool == true)
        let encoded = try JSONEncoder().encode(fresh.entitlement)
        let decoded = try JSONDecoder().decode(EntitlementSnapshot.self, from: encoded)
        precondition(!decoded.lifetime && decoded.verifiedAt == nil)
        print("Passed internal Pro checks: native access, JavaScript bridge, legacy features, and no persisted purchase override.")
    }
}
