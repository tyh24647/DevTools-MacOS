import Foundation

@main
struct EntitlementChecks {
    static func main() throws {
        let now = Date().timeIntervalSince1970
        precondition(!AppConfiguration().entitlement.isPro, "Fresh installs must start free")
        precondition(!EntitlementSnapshot(lifetime: true).isPro, "Unverified legacy lifetime access must not unlock Pro")
        precondition(!EntitlementSnapshot(subscriptionExpiresAt: now + 3600).isPro, "An unverified expiry must not unlock Pro")
        precondition(EntitlementSnapshot(lifetime: true, verifiedAt: now).isPro, "Verified lifetime access must unlock Pro")
        precondition(EntitlementSnapshot(subscriptionExpiresAt: now + 3600, verifiedAt: now).isPro, "An active verified subscription must unlock Pro")
        precondition(!EntitlementSnapshot(subscriptionExpiresAt: now - 3600, verifiedAt: now).isPro, "Expired subscriptions must lock Pro")
        precondition(!EntitlementSnapshot(verifiedAt: now).isPro, "A refreshed empty entitlement must remain free")
        let legacy = try JSONDecoder().decode(EntitlementSnapshot.self, from: Data(#"{"lifetime":true}"#.utf8))
        precondition(!legacy.isPro, "Previously persisted unverified lifetime access must remain locked")
        var configuration = AppConfiguration()
        configuration.entitlement = legacy
        let freeBridge = try configuration.bridgeObject()
        precondition(freeBridge["pro"] as? Bool == false, "Safari must receive free access for an unverified cache")
        configuration.entitlement = EntitlementSnapshot(lifetime: true, verifiedAt: now)
        let proBridge = try configuration.bridgeObject()
        precondition(proBridge["pro"] as? Bool == true, "Safari must receive verified Pro access")
        let roundTrip = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(configuration))
        precondition(roundTrip.entitlement.isPro, "Verified access must survive persistence")
        print("Passed 11 entitlement checks: fresh install, legacy caches, verified purchases, expiry, Safari bridge, and persistence.")
    }
}
