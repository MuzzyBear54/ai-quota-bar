import Foundation

// MARK: - Gemini API ledger

/// Reads the controller's monthly Gemini API ledger.
///
/// This is **not** Cloud Billing. The ledger is only reported as current when
/// spent, limit and reservations are all valid; any missing or malformed input
/// leaves `remaining` unknown instead of substituting zero.
///
/// Accounting:
/// - `limit` is the sum of the policy pools (advisor + discretionary + safety).
/// - `remaining` is the ledger figure: limit − spent − reservations.
/// - `spendable` excludes the non-spendable safety reserve.
/// - `spendableLimit` is the cap on spendable funds: limit − safety.
public struct GeminiBudgetProvider: QuotaProvider {
    public let id: ProviderID = .geminiAPI
    public let budgetURL: URL
    public let policyURL: URL

    public init(budgetURL: URL, policyURL: URL) {
        self.budgetURL = budgetURL
        self.policyURL = policyURL
    }

    public func snapshot(now: Date) async -> ProviderSnapshot {
        guard FileManager.default.fileExists(atPath: budgetURL.path) else {
            return ProviderSnapshot(
                id: id,
                subtitle: "Monthly budget",
                health: .unavailable,
                statusText: "Budget ledger not found",
                diagnostic: QuotaReadError.missingFile(budgetURL.path).errorDescription
            )
        }

        let parsed: FileStampCache.ParsedRoot
        do {
            parsed = try await FileStampCache.shared.jsonRoot(for: budgetURL)
        } catch {
            return ProviderSnapshot(
                id: id,
                subtitle: "Monthly budget",
                health: .unavailable,
                statusText: "Budget ledger unreadable",
                diagnostic: "Could not read \(budgetURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        guard let root = parsed.object else {
            return ProviderSnapshot(
                id: id,
                subtitle: "Monthly budget",
                health: .unavailable,
                statusText: "Budget ledger unreadable",
                diagnostic: "Budget file is not a JSON object."
            )
        }

        var issues: [String] = []

        // --- Spent ---------------------------------------------------------
        var spent: Decimal?
        var advisorSpent: Decimal?
        var discretionarySpent: Decimal?
        if let spentObject = JSONCoerce.dictionary(root["spent"]) {
            advisorSpent = JSONCoerce.decimal(spentObject["advisor"])
            discretionarySpent = JSONCoerce.decimal(spentObject["discretionary"])
            if let advisor = advisorSpent, let discretionary = discretionarySpent {
                spent = advisor + discretionary
            } else {
                if advisorSpent == nil {
                    issues.append("spent.advisor missing or non-numeric")
                }
                if discretionarySpent == nil {
                    issues.append("spent.discretionary missing or non-numeric")
                }
            }
        } else {
            issues.append("spent object missing")
        }

        // --- Reservations --------------------------------------------------
        let reservation = reservationSummary(root["reservations"])
        let reserved = reservation.total
        issues.append(contentsOf: reservation.issues)

        // --- Policy / limit ------------------------------------------------
        let policy = await policyPools()
        if let issue = policy.issue {
            issues.append(issue)
        }
        let limit = policy.total
        let safety = policy.safety

        // --- Completeness --------------------------------------------------
        let complete = spent != nil && limit != nil && reserved != nil
        var remaining: Decimal?
        if complete, let spent, let limit, let reserved {
            remaining = limit - spent - reserved
        }

        var spendable: Decimal?
        if complete, let spent, let limit, let reserved, let safety {
            spendable = max(0, limit - spent - reserved - safety)
        }

        var spendableLimit: Decimal?
        if let advisorLimit = policy.advisor,
           let discretionaryLimit = policy.discretionary {
            spendableLimit = advisorLimit + discretionaryLimit
        }

        let pools = makePools(
            policy: policy,
            reservation: reservation,
            advisorSpent: advisorSpent,
            discretionarySpent: discretionarySpent
        )

        let statusText: String?
        if complete {
            statusText = nil
        } else if reservation.unavailable {
            // A missing/null reservations key means the ledger is incomplete,
            // not that nothing is reserved.
            statusText = "Ledger incomplete · reservations unavailable"
        } else {
            statusText = "Ledger incomplete · remaining unknown"
        }

        var note = "Controller ledger — not Cloud Billing"
        if let safety {
            note += " · \(QuotaFormat.money(safety, code: "USD")) safety reserve is non-spendable"
        }

        let money = MoneyFigure(
            remaining: remaining,
            limit: limit,
            spent: spent,
            currencyCode: "USD",
            periodLabel: Self.periodLabel(from: JSONCoerce.string(root["month"])),
            provenance: .controllerLedger,
            note: note,
            spendable: spendable,
            spendableLimit: spendableLimit,
            reserved: reserved,
            reservationCount: reservation.count,
            pools: pools
        )

        let details = detailRows(
            money: money,
            policy: policy,
            reservation: reservation,
            remaining: remaining,
            spendable: spendable,
            spendableLimit: spendableLimit,
            safety: safety
        )

        return ProviderSnapshot(
            id: id,
            subtitle: "Monthly budget",
            health: complete ? .ok : .error,
            statusText: statusText,
            windows: [],
            money: money,
            observedAt: Self.modificationDate(of: budgetURL),
            note: "Controller ledger — not Cloud Billing",
            diagnostic: issues.isEmpty ? nil : issues.joined(separator: "; "),
            provenance: .controllerLedger,
            sourceSummary: "OpenCode controller ledger · not Cloud Billing",
            details: details
        )
    }

    // MARK: Reservations

    private struct ReservationSummary {
        var total: Decimal?
        var count: Int?
        var byPool: [String: Decimal] = [:]
        var unidentified: Decimal?
        var issues: [String] = []
        var unavailable = false
    }

    /// Sums numeric reservation amounts from either a map or an array.
    /// A missing or null key is unknown (never zero); an explicitly present
    /// empty map is a valid zero. Any non-numeric or unexpected entry makes the
    /// total unknown as well.
    private func reservationSummary(_ value: Any?) -> ReservationSummary {
        var summary = ReservationSummary()
        guard let value else {
            summary.issues = ["reservations key missing"]
            summary.unavailable = true
            return summary
        }
        if value is NSNull {
            summary.issues = ["reservations is null"]
            summary.unavailable = true
            return summary
        }

        var total: Decimal = 0
        var count = 0
        var byPool: [String: Decimal] = [:]
        var unidentified: Decimal = 0
        var valid = true

        func addEntry(_ key: String, _ entry: Any) {
            var amount: Decimal?
            var pool: String?
            if let direct = JSONCoerce.decimal(entry) {
                amount = direct
            } else if let object = entry as? [String: Any] {
                amount = JSONCoerce.decimal(object["amount"])
                pool = JSONCoerce.string(object["pool"])?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
            }
            guard let amount else {
                valid = false
                summary.issues.append("reservation \(key) is non-numeric")
                return
            }
            total += amount
            count += 1
            if let pool, ["advisor", "discretionary", "safety"].contains(pool) {
                byPool[pool, default: 0] += amount
            } else {
                // Missing, empty, or unrecognized pool names cannot be tied to
                // a specific pool. Treat them as unallocated.
                unidentified += amount
            }
        }

        if let map = value as? [String: Any] {
            for (key, entry) in map {
                addEntry(key, entry)
            }
        } else if let array = value as? [Any] {
            for (index, entry) in array.enumerated() {
                addEntry("[\(index)]", entry)
            }
        } else {
            summary.issues = ["reservations has an unexpected shape"]
            summary.unavailable = false
            return summary
        }

        guard valid else {
            return summary
        }
        summary.total = total
        summary.count = count
        summary.byPool = byPool
        summary.unidentified = unidentified > 0 ? unidentified : nil
        return summary
    }

    // MARK: Policy

    private struct PolicyPools {
        var advisor: Decimal?
        var discretionary: Decimal?
        var safety: Decimal?
        var issue: String?

        var total: Decimal? {
            guard let advisor, let discretionary, let safety else { return nil }
            return advisor + discretionary + safety
        }

        var hasAny: Bool {
            advisor != nil || discretionary != nil || safety != nil
        }
    }

    private func policyPools() async -> PolicyPools {
        guard FileManager.default.fileExists(atPath: policyURL.path) else {
            return PolicyPools(
                advisor: nil,
                discretionary: nil,
                safety: nil,
                issue: "policy.gemini.pools unavailable (policy file missing); monthly limit unknown"
            )
        }
        guard let policy = (try? await FileStampCache.shared.jsonRoot(for: policyURL))?.object,
              let pools = JSONCoerce.dictionary(
                  JSONCoerce.dictionary(policy["gemini"])?["pools"]
              ) else {
            return PolicyPools(
                advisor: nil,
                discretionary: nil,
                safety: nil,
                issue: "policy.gemini.pools unreadable; monthly limit unknown"
            )
        }

        let advisor = JSONCoerce.decimal(pools["advisor"])
        let discretionary = JSONCoerce.decimal(pools["discretionary"])
        let safety = JSONCoerce.decimal(pools["safety"])
        if advisor == nil || discretionary == nil || safety == nil {
            return PolicyPools(
                advisor: advisor,
                discretionary: discretionary,
                safety: safety,
                issue: "policy.gemini.pools incomplete; monthly limit unknown"
            )
        }
        return PolicyPools(
            advisor: advisor,
            discretionary: discretionary,
            safety: safety,
            issue: nil
        )
    }

    // MARK: Pools

    private func makePools(
        policy: PolicyPools,
        reservation: ReservationSummary,
        advisorSpent: Decimal?,
        discretionarySpent: Decimal?
    ) -> [MoneyPool] {
        guard policy.hasAny else { return [] }
        var pools: [MoneyPool] = []
        let hasUnallocated = (reservation.unidentified ?? 0) > 0

        func reserved(for pool: String) -> Decimal? {
            guard reservation.total != nil else { return nil }
            return reservation.byPool[pool] ?? 0
        }

        func spendablePool(
            id: String,
            label: String,
            limit: Decimal?,
            spent: Decimal?
        ) -> MoneyPool {
            // An unallocated reservation could belong to any spendable pool.
            // Do not claim zero reserved for named pools in that case.
            if hasUnallocated {
                return MoneyPool(
                    id: id,
                    label: label,
                    limit: limit,
                    spent: spent,
                    reserved: nil,
                    available: nil,
                    note: "Unallocated reservation; pool availability unknown"
                )
            }
            let reservedValue = reserved(for: id)
            let available: Decimal?
            if let limit, let spent, let reservedValue {
                available = max(0, limit - spent - reservedValue)
            } else {
                available = nil
            }
            return MoneyPool(
                id: id,
                label: label,
                limit: limit,
                spent: spent,
                reserved: reservedValue,
                available: available
            )
        }

        if policy.advisor != nil || advisorSpent != nil {
            pools.append(
                spendablePool(
                    id: "advisor",
                    label: "Advisor",
                    limit: policy.advisor,
                    spent: advisorSpent
                )
            )
        }
        if policy.discretionary != nil || discretionarySpent != nil {
            pools.append(
                spendablePool(
                    id: "discretionary",
                    label: "Discretionary",
                    limit: policy.discretionary,
                    spent: discretionarySpent
                )
            )
        }
        if let safety = policy.safety {
            pools.append(
                MoneyPool(
                    id: "safety",
                    label: "Safety reserve",
                    limit: safety,
                    spent: nil,
                    reserved: reservation.total != nil ? 0 : nil,
                    available: 0,
                    note: "Non-spendable reserve"
                )
            )
        }
        return pools
    }

    // MARK: Details

    private func detailRows(
        money: MoneyFigure,
        policy: PolicyPools,
        reservation: ReservationSummary,
        remaining: Decimal?,
        spendable: Decimal?,
        spendableLimit: Decimal?,
        safety: Decimal?
    ) -> [DetailRow] {
        var rows: [DetailRow] = []

        if let period = money.periodLabel {
            rows.append(DetailRow(id: "gemini.period", label: "Period", value: period))
        }
        if let spendableLimit {
            rows.append(
                DetailRow(
                    id: "gemini.spendable-cap",
                    label: "Spendable cap",
                    value: QuotaFormat.money(spendableLimit, code: "USD")
                )
            )
        }
        if let spendable {
            rows.append(
                DetailRow(
                    id: "gemini.spendable",
                    label: "Spendable",
                    value: QuotaFormat.money(spendable, code: "USD")
                )
            )
        }
        if let remaining {
            rows.append(
                DetailRow(
                    id: "gemini.ledger-remaining",
                    label: "Ledger remaining",
                    value: QuotaFormat.money(remaining, code: "USD")
                )
            )
        }

        for pool in money.pools {
            var value = poolDescription(pool)
            if let note = pool.note, !note.isEmpty, pool.id != "safety" {
                value += " · \(note)"
            }
            rows.append(
                DetailRow(
                    id: "gemini.pool.\(pool.id)",
                    label: "\(pool.label) pool",
                    value: value
                )
            )
        }

        if let count = reservation.count {
            if count == 0 {
                rows.append(
                    DetailRow(id: "gemini.reservations", label: "Reservations", value: "none")
                )
            } else {
                rows.append(
                    DetailRow(
                        id: "gemini.reservations",
                        label: "Reservations",
                        value: "\(count) · \(QuotaFormat.money(reservation.total, code: "USD"))"
                    )
                )
            }
        } else {
            rows.append(
                DetailRow(
                    id: "gemini.reservations",
                    label: "Reservations",
                    value: "unavailable"
                )
            )
        }

        if let unidentified = reservation.unidentified, unidentified > 0 {
            rows.append(
                DetailRow(
                    id: "gemini.reservations-unidentified",
                    label: "Unidentified reservations",
                    value: QuotaFormat.money(unidentified, code: "USD")
                )
            )
            rows.append(
                DetailRow(
                    id: "gemini.reservations-allocation",
                    label: "Reservation allocation",
                    value: "Unallocated reservation; pool availability unknown"
                )
            )
        }

        if let safety {
            rows.append(
                DetailRow(
                    id: "gemini.safety",
                    label: "Safety reserve",
                    value: "\(QuotaFormat.money(safety, code: "USD")) non-spendable"
                )
            )
        }

        rows.append(
            DetailRow(
                id: "gemini.credits",
                label: "Credits",
                value: "Google AI Studio promotional credits are not readable locally"
            )
        )
        rows.append(
            DetailRow(
                id: "gemini.scope",
                label: "Scope",
                value: "OpenCode local spend cap, not Google Cloud Billing"
            )
        )
        return rows
    }

    private func poolDescription(_ pool: MoneyPool) -> String {
        if pool.id == "safety" {
            return "\(QuotaFormat.money(pool.limit, code: "USD")) non-spendable"
        }
        var parts: [String] = []
        if let spent = pool.spent {
            parts.append("\(QuotaFormat.money(spent, code: "USD")) spent")
        }
        if let reserved = pool.reserved, reserved > 0 {
            parts.append("\(QuotaFormat.money(reserved, code: "USD")) reserved")
        }
        if let available = pool.available {
            parts.append("\(QuotaFormat.money(available, code: "USD")) available")
        } else {
            parts.append("available unknown")
        }
        if let limit = pool.limit {
            parts.append("of \(QuotaFormat.money(limit, code: "USD"))")
        }
        return parts.isEmpty ? "unknown" : parts.joined(separator: " · ")
    }

    // MARK: Helpers

    private static func modificationDate(of url: URL) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date
    }

    private static func periodLabel(from month: String?) -> String? {
        guard let month, !month.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let input = DateFormatter()
        input.locale = Locale(identifier: "en_US_POSIX")
        input.timeZone = TimeZone(secondsFromGMT: 0)
        input.dateFormat = "yyyy-MM"
        guard let date = input.date(from: month) else {
            // Already-human string, e.g. "December 2026".
            return month
        }
        let output = DateFormatter()
        output.locale = Locale(identifier: "en_US_POSIX")
        output.timeZone = TimeZone(secondsFromGMT: 0)
        output.dateFormat = "MMMM yyyy"
        return output.string(from: date)
    }
}
