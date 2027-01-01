import Foundation
import QuotaCore

// MARK: - v2.1: designs of the panel, warnings and marks that can be switched off

func v21Checks() -> [(String, () async throws -> Void)] {
    [
        ("v21/display-defaults", checkDisplayDefaults),
        ("v21/display-round-trip", checkDisplayRoundTrip),
        ("v21/pace-warnings-off", checkPaceWarningsOff),
    ]
}

private let now21 = Date(timeIntervalSince1970: 1_800_000_000)

func checkDisplayDefaults() throws {
    // Preferences as version 2.0 stored them look as before.
    let stored = #"{"display":{"compact":false,"collapsed":["openai"]},"menuBarMode":"minimal","settingsTab":4}"#
    let old = try JSONDecoder().decode(AppPreferences.self, from: Data(stored.utf8))
    expectEqual(old.display.design, .table, "the design of 2.0")
    expect(old.display.warnsAboutPace && old.display.marksEvenUse, "warnings and marks are on")
    expectEqual(old.display.collapsed, [.openAI], "values of older versions stay")
    expectEqual(old.settingsTab, 4, "the other preferences too")

    // A design that this version does not know must not cost the rest.
    let later = #"{"display":{"design":"hologram","warnsAboutPace":false},"menuBarMode":"minimal"}"#
    let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data(later.utf8))
    expectEqual(decoded.display.design, .table, "an unknown design falls back to the table")
    expect(!decoded.display.warnsAboutPace, "the choice beside it is kept")
    expectEqual(decoded.menuBarMode, .minimal, "and so is everything else")
    let wrong = #"{"display":{"design":3}}"#
    expectEqual(try JSONDecoder().decode(AppPreferences.self, from: Data(wrong.utf8)).display.design, .table, "a value of the wrong type")
}

func checkDisplayRoundTrip() throws {
    for design in PanelDesign.allCases {
        var preferences = AppPreferences()
        preferences.display.design = design
        preferences.display.warnsAboutPace = false
        preferences.display.marksEvenUse = false
        let data = try JSONEncoder().encode(preferences)
        expectEqual(try JSONDecoder().decode(AppPreferences.self, from: data), preferences, "\(design.label) is stored")
        // Versions before 2.1 cannot read the blob without these two.
        let display = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["display"] as? [String: Any]
        expect(display?["compact"] != nil && display?["collapsed"] != nil, "an older version can still read it")
    }
}

func checkPaceWarningsOff() {
    // 40 % used in the last hour and 40 % left: empty long before the reset.
    let window = QuotaWindow(id: "claude.session", label: "5-hour", kind: .fiveHour, remainingFraction: 0.4,
                             resetsAt: now21.addingTimeInterval(2 * 3600), windowDuration: 5 * 3600, observedAt: now21)
    let snapshot = ProviderSnapshot(id: .claudePro, health: .ok, windows: [window], observedAt: now21, provenance: .live,
                                    loginExpiresAt: now21.addingTimeInterval(86_400))
    let samples = [UsageSample(at: now21.addingTimeInterval(-3600), remaining: 0.8, resetsAt: window.resetsAt)]
    func kinds(_ warns: Bool) -> [PanelNotice.Kind] {
        PanelModel.accounts(snapshots: [snapshot], preferences: ProviderPreferences(),
                            trends: [.claudePro: ["claude.session": samples]], warnsAboutPace: warns,
                            now: now21).first?.notices.map(\.kind) ?? []
    }
    expectEqual(kinds(true), [.runsOut, .loginExpires], "both warnings")
    expectEqual(kinds(false), [.loginExpires], "without the pace; the login still counts")
}
