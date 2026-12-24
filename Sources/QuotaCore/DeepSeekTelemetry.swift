import Foundation

// MARK: - DeepSeek

/// Reading the DeepSeek balance is not authorized. This provider performs no
/// file, credential or network access; it only reports why no balance is shown.
public struct DeepSeekProvider: QuotaProvider {
    public let id: ProviderID = .deepSeek

    public init() {}

    public func snapshot(now: Date) async -> ProviderSnapshot {
        ProviderSnapshot(
            id: id,
            health: .unavailable,
            statusText: "Not available",
            note: "No authorized balance access",
            diagnostic: "Balance not read: the account belongs to a third party, and API access issued for inference does not authorize account-wide financial inspection. AI Quota Bar does not read provider credentials."
        )
    }
}
