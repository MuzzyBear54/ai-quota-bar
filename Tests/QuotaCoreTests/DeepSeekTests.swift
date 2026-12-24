import Foundation
import QuotaCore

func checkDeepSeekUnavailable() async {
    let snapshot = await DeepSeekProvider().snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.id, .deepSeek, "DeepSeek id")
    expectEqual(snapshot.health, .unavailable, "DeepSeek is unavailable")
    expectEqual(
        snapshot.note,
        "No authorized balance access",
        "DeepSeek balance-access note"
    )
    expect(snapshot.windows.isEmpty, "DeepSeek has no quota windows")
    expectNil(snapshot.money, "DeepSeek has no money figure")
}

func checkDeepSeekBlockerWording() async {
    let snapshot = await DeepSeekProvider().snapshot(now: TestSupport.epoch)

    expectEqual(
        snapshot.diagnostic,
        "Balance not read: the account belongs to a third party, and API access issued for "
            + "inference does not authorize account-wide financial inspection. "
            + "AI Quota Bar does not read provider credentials.",
        "DeepSeek diagnostic states the authorization blocker"
    )
    expectEqual(snapshot.statusText, "Not available", "DeepSeek status is unchanged")
}
