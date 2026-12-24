import Foundation
import QuotaCore

private func claudeWindow(_ snapshot: ProviderSnapshot, _ id: String) -> QuotaWindow? {
    snapshot.windows.first { $0.id == id }
}

func checkClaudeFresh() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let updated = now.addingTimeInterval(-5 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: updated,
            fiveHourUtilization: 0.64,
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayUtilization: 0.19,
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .ok, "fresh telemetry is ok")
    expectEqual(snapshot.windows.count, 2, "two Claude windows")
    expect(snapshot.observedAt == updated, "observedAt comes from claude.updatedAt")
    expectNil(snapshot.statusText, "fresh snapshot has no stale status")
    guard let fiveHour = expectNotNil(claudeWindow(snapshot, "claude.fiveHour"), "five-hour window"),
          let sevenDay = expectNotNil(claudeWindow(snapshot, "claude.sevenDay"), "seven-day window") else {
        return
    }
    expectClose(fiveHour.remainingFraction, 0.36, "remaining = 1 - utilization")
    expectClose(sevenDay.remainingFraction, 0.81, "remaining = 1 - utilization")
    expectEqual(fiveHour.kind, .fiveHour, "five-hour kind")
    expectEqual(sevenDay.kind, .weekly, "seven-day kind")
}

func checkClaudeUtilizationZeroAndOne() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourUtilization: 0,
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayUtilization: 1,
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .ok, "boundary utilizations are valid")
    expectClose(claudeWindow(snapshot, "claude.fiveHour")?.remainingFraction, 1.0, "0% used => 100% remaining")
    expectClose(claudeWindow(snapshot, "claude.sevenDay")?.remainingFraction, 0.0, "100% used => 0% remaining")
}

func checkClaudeOutOfRangeUtilization() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourUtilization: -0.2,
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayUtilization: 1.5,
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "out-of-range values are not measured")
    expectEqual(snapshot.statusText, "No measured Claude windows", "explicit no-measurement status")
    expectNil(claudeWindow(snapshot, "claude.fiveHour")?.remainingFraction, "negative utilization is invalid")
    expectNil(claudeWindow(snapshot, "claude.sevenDay")?.remainingFraction, ">1 utilization is invalid")
}

func checkClaudeStale() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let updated = now.addingTimeInterval(-26 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: updated,
            fiveHourUtilization: 0.64,
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayUtilization: 0.19,
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "26 minutes old is stale")
    expectClose(
        claudeWindow(snapshot, "claude.fiveHour")?.remainingFraction,
        0.36,
        "stale data keeps its measured value"
    )
    expect(snapshot.statusText?.contains("Stale") == true, "stale status is labelled")
}

func checkClaudeStaleResetPassed() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let updated = now.addingTimeInterval(-26 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: updated,
            fiveHourUtilization: 0.64,
            fiveHourResetsAt: now.addingTimeInterval(-60),
            sevenDayUtilization: 0.19,
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "stale telemetry stays stale")
    expectNil(
        claudeWindow(snapshot, "claude.fiveHour")?.remainingFraction,
        "stale and reset-passed five-hour value is meaningless"
    )
    expectClose(
        claudeWindow(snapshot, "claude.sevenDay")?.remainingFraction,
        0.81,
        "still-valid seven-day value is kept"
    )
    expectEqual(
        snapshot.statusText,
        "Window reset passed · awaiting fresh usage",
        "reset-passed status"
    )
}

func checkClaudeOlderThanSixHours() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-7 * 60 * 60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400)
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .stale, "seven-hour-old telemetry is stale")
    expectEqual(
        snapshot.note,
        "Telemetry older than 6 h; controller treats it as unknown",
        "six-hour controller note"
    )
}

func checkClaudeControllerNote() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let now = TestSupport.epoch
    let until = now.addingTimeInterval(2 * 60 * 60)
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        Fixtures.claudeState(
            updatedAt: now.addingTimeInterval(-60),
            fiveHourResetsAt: now.addingTimeInterval(3600),
            sevenDayResetsAt: now.addingTimeInterval(86_400),
            controllerUntil: until
        ),
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: now)

    expectEqual(snapshot.health, .ok, "controller scope does not change quota health")
    guard let note = expectNotNil(snapshot.controllerNote, "controller note") else { return }
    expect(note.contains("Controller pause until"), "controller pause text")
    expectEqual(snapshot.windows.count, 2, "controller pause is not exposed as a quota window")
    expectNil(snapshot.money, "controller pause is not money")
}

func checkClaudeMissingClaudeObject() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeJSON(
        [
            "version": 1,
            "updatedAt": TestSupport.milliseconds(TestSupport.epoch),
        ],
        to: url
    )

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .unavailable, "state without claude object is unavailable")
    expectEqual(snapshot.statusText, "No Claude telemetry", "explicit no-telemetry status")
    _ = expectNotNil(snapshot.diagnostic, "missing claude object diagnostic")
}

func checkClaudeMissingFile() async {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("does-not-exist-\(UUID().uuidString)/state.json")
    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .unavailable, "missing file is unavailable")
    _ = expectNotNil(snapshot.diagnostic, "missing file diagnostic")
    expect(snapshot.windows.isEmpty, "no invented windows")
}

func checkClaudeMalformedJSON() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let url = directory.appendingPathComponent("state.json")
    try TestSupport.writeText("{ not valid json", to: url)

    let snapshot = await ClaudeAvailabilityProvider(fileURL: url).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .unavailable, "malformed JSON is unavailable")
    _ = expectNotNil(snapshot.diagnostic, "malformed JSON diagnostic")
}
