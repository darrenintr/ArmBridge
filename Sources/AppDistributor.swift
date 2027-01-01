// Catalyst has no MarketplaceKit. A local development archive has no store
// distributor. Supply only that query, with Swift's resilient enum ABI.
public enum AppDistributor {
    case appStore, testFlight, marketplace(String), web, other

    public static var current: Self {
        get async throws { .other }
    }
}
