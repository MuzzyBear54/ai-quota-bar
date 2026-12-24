import Foundation
import QuotaCore

private func budgetProvider(_ directory: URL) -> GeminiBudgetProvider {
    GeminiBudgetProvider(
        budgetURL: directory.appendingPathComponent("budget.json"),
        policyURL: directory.appendingPathComponent("policy.json")
    )
}

func checkBudgetNormal() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    let budgetURL = directory.appendingPathComponent("budget.json")
    try TestSupport.writeJSON(Fixtures.budget(), to: budgetURL)
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )
    let modified = TestSupport.epoch.addingTimeInterval(-120)
    try TestSupport.setModificationDate(modified, for: budgetURL)

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .ok, "readable ledger is ok")
    expectEqual(snapshot.id, .geminiAPI, "Gemini API id")
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }
    expectClose(TestSupport.money(money.limit), 10.0, "limit is advisor + discretionary + safety")
    expectClose(TestSupport.money(money.spent), 3.75, "spent is advisor + discretionary")
    expectClose(TestSupport.money(money.remaining), 6.25, "remaining = limit - spent")
    expectEqual(money.currencyCode, "USD", "currency")
    expectEqual(money.periodLabel, "December 2026", "month label")
    expectEqual(money.provenance, .controllerLedger, "controller ledger provenance")
    expect(
        money.note?.contains("Controller ledger — not Cloud Billing") == true,
        "money note names the controller ledger"
    )
    expect(
        money.note?.contains("safety reserve") == true,
        "money note explains the non-spendable safety reserve"
    )
    expectEqual(snapshot.note, "Controller ledger — not Cloud Billing", "snapshot provenance note")
    expectClose(
        snapshot.observedAt?.timeIntervalSince1970,
        modified.timeIntervalSince1970,
        accuracy: 1,
        "observedAt uses budget mtime"
    )
}

func checkBudgetReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(
            reservations: [
                "reservation-a": 0.5,
                "reservation-b": ["amount": 0.25],
            ]
        ),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(
        TestSupport.money(money.remaining),
        5.5,
        "reservations are deducted from remaining"
    )
    expectNil(snapshot.diagnostic, "supported reservation shapes have no diagnostic")
}

func checkBudgetArrayReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(reservations: [0.1, ["amount": 0.2]]),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(
        TestSupport.money(money.remaining),
        6.25 - 0.3,
        "array reservations are summed"
    )
}

func checkBudgetUnexpectedReservationShape() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(reservations: "not-a-number"),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "unexpected reservation shape is incomplete")
    expectEqual(
        snapshot.statusText,
        "Ledger incomplete · remaining unknown",
        "incomplete ledger status"
    )
    expectNil(money.remaining, "remaining is unknown, not zero-substituted")
    expect(snapshot.diagnostic?.contains("reservations") == true, "shape problem is diagnosed")
}

func checkBudgetMissingReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        [
            "month": "2026-12",
            "spent": ["advisor": 1.25, "discretionary": 2.5],
        ],
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "missing reservations is incomplete")
    expectEqual(
        snapshot.statusText,
        "Ledger incomplete · reservations unavailable",
        "missing reservations status"
    )
    expectNil(money.remaining, "missing reservations is not zero-substituted")
    expect(
        snapshot.diagnostic?.contains("reservations") == true,
        "missing reservations is diagnosed"
    )
}

func checkBudgetNullReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(reservations: NSNull()),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "null reservations is incomplete")
    expectEqual(
        snapshot.statusText,
        "Ledger incomplete · reservations unavailable",
        "null reservations status"
    )
    expectNil(money.remaining, "null reservations is not zero-substituted")
    expect(snapshot.diagnostic?.contains("null") == true, "null reservations is diagnosed")
}

func checkBudgetEmptyReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(reservations: [String: Any]()),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .ok, "explicit empty reservations is a valid zero")
    expectNil(snapshot.statusText, "complete ledger has no status")
    expectClose(
        TestSupport.money(money.remaining),
        6.25,
        "empty reservations deduct nothing"
    )
    expectNil(snapshot.diagnostic, "empty reservations is not a diagnostic")
}

func checkBudgetMalformedReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(reservations: true),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "malformed reservations is incomplete")
    expectNil(money.remaining, "malformed reservations is unknown, not zero")
    expect(
        snapshot.diagnostic?.contains("unexpected shape") == true,
        "malformed reservations is diagnosed"
    )
}

func checkBudgetMonthLabel() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(month: "2027-01"),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.money?.periodLabel, "January 2027", "month label")
}

func checkBudgetMissingFile() async {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("missing-budget-\(UUID().uuidString)")
    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .unavailable, "missing ledger is unavailable")
    expectNil(snapshot.money, "no invented money")
    _ = expectNotNil(snapshot.diagnostic, "missing ledger diagnostic")
}

func checkBudgetMalformed() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeText("{nope", to: directory.appendingPathComponent("budget.json"))
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)

    expectEqual(snapshot.health, .unavailable, "malformed ledger is unavailable")
    _ = expectNotNil(snapshot.diagnostic, "malformed ledger diagnostic")
}

func checkBudgetWithoutPolicy() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(),
        to: directory.appendingPathComponent("budget.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "missing policy makes the ledger incomplete")
    expectEqual(
        snapshot.statusText,
        "Ledger incomplete · remaining unknown",
        "incomplete ledger status"
    )
    expectNil(money.remaining, "limit is unknown without policy")
    expectNil(money.limit, "no invented limit")
    expectClose(TestSupport.money(money.spent), 3.75, "spent is still valid")
    expect(
        snapshot.diagnostic?.contains("policy.gemini.pools") == true,
        "policy problem is diagnosed"
    )
}

func checkBudgetMissingSpent() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        [
            "month": "2026-12",
            "reservations": [String: Any](),
        ],
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "missing spent is incomplete")
    expectEqual(snapshot.statusText, "Ledger incomplete · remaining unknown", "incomplete status")
    expectNil(money.spent, "missing spent is not fabricated")
    expectNil(money.remaining, "remaining is unknown")
    expectClose(TestSupport.money(money.limit), 10.0, "valid policy limit is still shown")
    expect(snapshot.diagnostic?.contains("spent") == true, "spent problem is diagnosed")
}

func checkBudgetNonNumericSpent() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        [
            "month": "2026-12",
            "spent": [
                "advisor": "not-a-number",
                "discretionary": 2.5,
            ],
            "reservations": [String: Any](),
        ],
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "non-numeric spent is incomplete")
    expectNil(money.spent, "partial spent is not fabricated")
    expectNil(money.remaining, "remaining is unknown")
    expect(snapshot.diagnostic?.contains("spent.advisor") == true, "bad spent field is diagnosed")
}

func checkBudgetBadReservationEntry() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(
            reservations: [
                "good": 0.5,
                "bad": "not-a-number",
            ]
        ),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "bad reservation entry is incomplete")
    expectNil(money.remaining, "remaining is unknown, not partially summed")
    expect(snapshot.diagnostic?.contains("reservation") == true, "bad reservation is diagnosed")
}

// MARK: - Spendable / pool math

func checkBudgetSpendablePools() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(TestSupport.money(money.remaining), 6.25, "ledger remaining")
    expectClose(TestSupport.money(money.spendable), 5.25, "spendable excludes safety")
    expectClose(TestSupport.money(money.spendableLimit), 9.0, "spendable cap is 9.00")
    expectClose(TestSupport.money(money.reserved), 0.0, "empty reservations are zero")
    expectEqual(money.reservationCount, 0, "empty reservations count as zero")
    expectEqual(money.pools.count, 3, "advisor, discretionary and safety pools")

    let advisor = money.pools.first { $0.id == "advisor" }
    let discretionary = money.pools.first { $0.id == "discretionary" }
    let safety = money.pools.first { $0.id == "safety" }
    expectClose(TestSupport.money(advisor?.limit), 4.0, "advisor limit")
    expectClose(TestSupport.money(advisor?.spent), 1.25, "advisor spent")
    expectClose(TestSupport.money(advisor?.reserved), 0.0, "advisor reserved")
    expectClose(TestSupport.money(advisor?.available), 2.75, "advisor available")
    expectClose(TestSupport.money(discretionary?.available), 2.5, "discretionary available")
    expectClose(TestSupport.money(safety?.available), 0.0, "safety is never spendable")
    expect(safety?.note?.contains("Non-spendable") == true, "safety note")

    expect(
        snapshot.details.contains { $0.id == "gemini.spendable-cap" },
        "spendable cap detail"
    )
    expect(
        snapshot.details.contains { $0.id == "gemini.pool.advisor" },
        "advisor pool detail"
    )
    expect(
        snapshot.details.contains { $0.id == "gemini.period" },
        "period detail"
    )
}

func checkBudgetPoolReservations() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(
            reservations: [
                "r1": ["amount": 0.5, "pool": "advisor"],
                "r2": ["amount": 0.25, "pool": "discretionary"],
            ]
        ),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(TestSupport.money(money.reserved), 0.75, "all reservations are summed")
    expectEqual(money.reservationCount, 2, "reservation count")
    expectClose(TestSupport.money(money.remaining), 5.5, "ledger remaining deducts reservations")
    expectClose(TestSupport.money(money.spendable), 4.5, "spendable deducts reservations and safety")

    let advisor = money.pools.first { $0.id == "advisor" }
    let discretionary = money.pools.first { $0.id == "discretionary" }
    let safety = money.pools.first { $0.id == "safety" }
    expectClose(TestSupport.money(advisor?.reserved), 0.5, "advisor reservation")
    expectClose(TestSupport.money(advisor?.available), 2.25, "advisor available after reservation")
    expectClose(TestSupport.money(discretionary?.reserved), 0.25, "discretionary reservation")
    expectClose(TestSupport.money(discretionary?.available), 2.25, "discretionary available")
    expectClose(TestSupport.money(safety?.available), 0.0, "safety stays non-spendable")
}

func checkBudgetUnattributedReservation() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(
            reservations: [
                "r1": ["amount": 0.5, "pool": "advisor"],
                "r2": 0.1,
            ]
        ),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(TestSupport.money(money.reserved), 0.6, "full reservation total is kept")
    expectClose(TestSupport.money(money.remaining), 5.65, "ledger remaining subtracts all")
    expectClose(TestSupport.money(money.spendable), 4.65, "spendable subtracts all and safety")

    let advisor = money.pools.first { $0.id == "advisor" }
    let discretionary = money.pools.first { $0.id == "discretionary" }
    expectNil(advisor?.reserved, "advisor reserved unknown with an unallocated reservation")
    expectNil(advisor?.available, "advisor available unknown with an unallocated reservation")
    expectNil(discretionary?.reserved, "discretionary reserved unknown")
    expectNil(discretionary?.available, "discretionary available unknown")
    expect(
        advisor?.note?.contains("Unallocated reservation") == true,
        "pool note explains the unallocated reservation"
    )
    expect(
        snapshot.details.contains { $0.id == "gemini.reservations-allocation" },
        "allocation detail is shown"
    )
}

func checkBudgetUnrecognizedPoolReservation() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(
            reservations: [
                "r1": ["amount": 0.2, "pool": "mystery"],
            ]
        ),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectClose(TestSupport.money(money.reserved), 0.2, "unrecognized pool is still reserved")
    expectClose(TestSupport.money(money.remaining), 6.05, "remaining subtracts the reservation")
    expectClose(TestSupport.money(money.spendable), 5.05, "spendable subtracts the reservation")
    for pool in money.pools where pool.id != "safety" {
        expectNil(pool.reserved, "\(pool.id) reserved unknown for an unrecognized pool")
        expectNil(pool.available, "\(pool.id) available unknown for an unrecognized pool")
    }
    expect(
        money.pools.first { $0.id == "safety" }?.available == 0,
        "safety remains 0 and non-spendable"
    )
}

func checkBudgetMissingReservationsHasNoSpendable() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        [
            "month": "2026-12",
            "spent": ["advisor": 1.25, "discretionary": 2.5],
        ],
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        Fixtures.policy(),
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectNil(money.spendable, "missing reservations leaves spendable unknown")
    expectClose(TestSupport.money(money.spendableLimit), 9.0, "cap is still known")
    expectNil(money.reservationCount, "missing reservations count is unknown")
    let advisor = money.pools.first { $0.id == "advisor" }
    expectNil(advisor?.reserved, "pool reserved is unknown, not zero")
}

func checkBudgetPolicyIncomplete() async throws {
    let directory = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(directory) }
    try TestSupport.writeJSON(
        Fixtures.budget(),
        to: directory.appendingPathComponent("budget.json")
    )
    try TestSupport.writeJSON(
        ["gemini": ["pools": ["advisor": 4, "discretionary": 5]]],
        to: directory.appendingPathComponent("policy.json")
    )

    let snapshot = await budgetProvider(directory).snapshot(now: TestSupport.epoch)
    guard let money = expectNotNil(snapshot.money, "ledger money figure") else { return }

    expectEqual(snapshot.health, .error, "incomplete policy is incomplete")
    expectNil(money.limit, "incomplete policy does not produce a limit")
    expectNil(money.remaining, "remaining is unknown")
    expect(snapshot.diagnostic?.contains("policy.gemini.pools") == true, "policy issue diagnosed")
}
