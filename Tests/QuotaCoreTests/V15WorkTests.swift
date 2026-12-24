import Foundation
import QuotaCore

// MARK: - v1.5: Claude Work (institutional Enterprise seat)

func v15WorkChecks() -> [(String, () async throws -> Void)] {
    [
        ("v15/provider-identity", checkWorkIdentity),
        ("v15/migration-real-v14-blob", checkMigrationFromRealV14Blob),
        ("v15/migration-custom-order", checkMigrationKeepsCustomOrder),
        ("v15/migration-idempotent", checkMigrationIdempotentAndRespectsDisable),
        ("v15/tolerant-decoding", checkTolerantProviderDecoding),
        ("v15/usage-text-fable", checkWorkUsageTextParsesFable),
        ("v15/metadata-enterprise", checkMetadataEnterprise),
        ("v15/metadata-pro", checkMetadataPro),
        ("v15/metadata-overflow-variants", checkMetadataOverflowVariants),
        ("v15/metadata-mismatch", checkMetadataMismatch),
        ("v15/metadata-file-safety", checkMetadataFileSafety),
        ("v15/history-rules", checkUsageHistoryRules),
        ("v15/provider-integration", checkWorkProviderIntegration),
        ("v15/paths-and-launch", checkWorkPathsAndLaunch),
        ("v15/list-price-format", checkListPriceFormat),
        ("v15/usage-progress-segments", checkUsageTextWithProgressSegments),
    ]
}

private let v15Now = Date(timeIntervalSince1970: 1_800_000_000)

// The `/usage` result text of an Enterprise seat, with the Fable window.
private let workUsageText = """
You are currently using your subscription to power your Claude Code usage

Current session: 7% used · resets Dec 23 at 4:40pm (Asia/Jerusalem)
Current week (all models): 2% used · resets Dec 23 at 11pm (Asia/Jerusalem)
Current week (Fable): 1% used · resets Dec 23 at 11pm (Asia/Jerusalem)
"""

private func usageEnvelope(_ text: String) -> Data {
    let object: [String: Any] = [
        "type": "result", "subtype": "success", "is_error": false, "local_command": "usage",
        "num_turns": 0, "total_cost_usd": 0, "duration_api_ms": 0,
        "usage": [
            "input_tokens": 0, "output_tokens": 0, "cache_creation_input_tokens": 0,
            "cache_read_input_tokens": 0, "service_tier": "standard",
            "server_tool_use": ["web_search_requests": 0, "web_fetch_requests": 0],
            "cache_creation": ["ephemeral_1h_input_tokens": 0, "ephemeral_5m_input_tokens": 0],
        ],
        "modelUsage": [String: Any](),
        "result": text,
        "credential_expires_at": "2027-01-21T00:00:00.000Z",
    ]
    return try! JSONSerialization.data(withJSONObject: object)
}

/// Shape of Claude Code's account file for the Work seat (identifiers and
/// e-mail replaced with fixture values; they must never surface).
private func enterpriseAccountFile(fetchedAt: Date, extra: [String: Any]? = nil) -> [String: Any] {
    [
        "oauthAccount": [
            "accountUuid": "00000000-aaaa-bbbb-cccc-000000000001",
            "emailAddress": "someone@example.com",
            "organizationUuid": "00000000-aaaa-bbbb-cccc-000000000002",
            "organizationName": "Work",
            "organizationType": "claude_enterprise",
            "seatTier": "enterprise_premium",
            "billingType": "stripe_subscription_contracted",
            "organizationRateLimitTier": "default_enterprise",
            "userRateLimitTier": "default_claude_max_5x",
            "hasExtraUsageEnabled": true,
        ],
        "projects": ["/Users/someone/private": ["history": ["secret prompt"]]],
        "cachedUsageUtilization": [
            "fetchedAtMs": fetchedAt.timeIntervalSince1970 * 1000,
            "accountUuid": "00000000-aaaa-bbbb-cccc-000000000001",
            "utilization": [
                "extra_usage": extra ?? [
                    "is_enabled": true, "monthly_limit": 0, "used_credits": 0, "currency": "USD",
                    "decimal_places": 2, "spend_limit_reached": false,
                ],
                "limits": [
                    ["kind": "session", "percent": 7, "percent_precise": 6.6,
                     "resets_at": "2026-12-23T14:40:00+00:00", "scope": NSNull()],
                    ["kind": "weekly_all", "percent": 2, "percent_precise": 1.9,
                     "resets_at": "2026-12-23T21:00:00+00:00", "scope": NSNull()],
                    ["kind": "weekly_scoped", "percent": 1, "percent_precise": 0.8,
                     "resets_at": "2026-12-23T21:00:00+00:00",
                     "scope": ["model": ["id": NSNull(), "display_name": "Fable"], "surface": NSNull()]],
                ],
                "weekly_scoped_shares": [
                    ["limit_index": 2, "used_percent_of_weekly": 0.4, "allowance_percent_of_weekly": 50],
                ],
            ],
        ],
    ]
}

private func workProfile(in directory: URL) -> ClaudeProfile {
    ClaudeProfile.work(
        cacheURL: directory.appendingPathComponent("claude-usage-work.json"),
        probeWorkspaceURL: directory.appendingPathComponent("claude-probe-work"),
        statusLineURL: directory.appendingPathComponent("statusline/work.json"),
        home: directory.appendingPathComponent("home", isDirectory: true)
    )
}

// MARK: Identity and preferences

func checkWorkIdentity() async throws {
    expectEqual(ProviderID.claudeWork.rawValue, "claude-work", "stable raw value")
    expectEqual(ProviderID.claudeWork.displayName, "Claude Work", "display name")
    expectEqual(ProviderID.claudeWork.shortLabel, "CW", "short label")
    expect(ProviderID.claudeWork.isClaude, "Work counts as a Claude account")
    expect(ProviderID.claudeWork.hasFiveHourAndWeekly, "five-hour and weekly windows")
    expectEqual(SnapshotFreshness.staleAfter(.claudeWork), 25 * 60, "same staleness as Claude 1/2")
    let all = ProviderID.allCases
    expectEqual(all.firstIndex(of: .claudeWork), all.firstIndex(of: .claudeProSecondary).map { $0 + 1 },
                "allCases keeps the Claude accounts together")
    expect(NotificationPreferences.defaultProviders.contains(.claudeWork), "notifications include Work by default")
    expect(BillingPreferences.supportedProviders.contains(.claudeWork), "billing settings offer Work")
    expect(ProviderPreferences().isVisibleInMenuBar(.claudeWork), "menu bar shows Work by default")
}

/// Preferences as version 1.4 stored them.
private let realV14Blob = """
{"alertStore":{"providers":[]},"batteryConscious":false,"billing":{"byProvider":[]},
"display":{"collapsed":[],"compact":false},"launchWorkingDirectory":"","menuBarMode":"minimal",
"notifications":{"billingLeadDays":3,"enabled":false,"failureThreshold":3,"providerRules":[],
"providers":["claude-pro-secondary","claude-pro","openai"],
"rules":["authRequired","failure","reset","exhausted","billingSoon","lowFiveHour","lowWeekly"]},
"providers":{"customNames":[],"enabled":["antigravity-claude","openai","antigravity-gemini","claude-pro-secondary","claude-pro"],
"menuBarVisible":["antigravity-claude","claude-pro-secondary","gemini-api","antigravity-gemini","claude-pro","deepseek","openai"],
"order":["claude-pro","claude-pro-secondary","openai","antigravity-gemini","antigravity-claude","gemini-api","deepseek"]},
"settingsTab":5,"shortcut":{"enabled":true,"keyCode":12,"keyLabel":"Q","modifiers":["command","control","option"]},
"terminal":"systemDefault","thresholds":{"critical":0.09999999999999999,"low":0.2}}
"""

func checkMigrationFromRealV14Blob() async throws {
    let prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(realV14Blob.utf8))
    expectEqual(prefs.providers.sanitizedOrder.map(\.rawValue),
                ["claude-pro", "claude-pro-secondary", "claude-work", "openai", "antigravity-gemini",
                 "antigravity-claude", "gemini-api", "deepseek"],
                "Work lands after Claude 2 and before OpenAI")
    expect(prefs.providers.isEnabled(.claudeWork), "Work enabled after migration")
    expect(prefs.providers.isVisibleInMenuBar(.claudeWork), "Work visible in the menu bar")
    expect(!prefs.providers.isEnabled(.geminiAPI) && !prefs.providers.isEnabled(.deepSeek),
           "previously disabled providers stay disabled")
    expect(prefs.notifications.providers.contains(.claudeWork), "Work joins notification participants")
    expectEqual(prefs.notifications.providers.count, 4, "no other provider added to notifications")
    expectEqual(prefs.menuBarMode, .minimal, "menu bar mode preserved")
    expectEqual(prefs.settingsTab, 5, "settings tab preserved")
    expectEqual(prefs.thresholds.low, 0.2, "thresholds preserved")
    expectEqual(prefs.providers.knownProviders, Set(ProviderID.allCases), "every provider now known")
}

func checkMigrationKeepsCustomOrder() async throws {
    let blob = """
    {"providers":{"customNames":["claude-pro-secondary","Research"],"enabled":["openai","claude-pro","claude-pro-secondary"],
    "menuBarVisible":["openai"],"order":["openai","antigravity-gemini","claude-pro","antigravity-claude","claude-pro-secondary","gemini-api","deepseek"]}}
    """
    let prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(blob.utf8))
    expectEqual(prefs.providers.sanitizedOrder.map(\.rawValue),
                ["openai", "antigravity-gemini", "claude-pro", "antigravity-claude", "claude-pro-secondary",
                 "claude-work", "gemini-api", "deepseek"],
                "user order kept; Work right after Claude 2")
    expectEqual(prefs.providers.displayName(for: .claudeProSecondary), "Research", "custom name kept")
    expect(prefs.providers.isEnabled(.claudeWork), "Work enabled")
    expect(!prefs.providers.isEnabled(.antigravityGemini), "a provider the user disabled stays disabled")
    expect(prefs.providers.menuBarVisible.contains(.claudeWork), "Work visible in the menu bar")
    expect(!prefs.providers.menuBarVisible.contains(.claudePro), "user's hidden providers stay hidden")
}

func checkMigrationIdempotentAndRespectsDisable() async throws {
    var prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(realV14Blob.utf8))
    prefs.providers.setEnabled(false, for: .claudeWork)
    prefs.providers.menuBarVisible.remove(.claudeWork)
    prefs.notifications.providers.remove(.claudeWork)
    prefs.providers.move(.claudeWork, before: .claudePro)
    let data = try JSONEncoder().encode(prefs)
    let again = try JSONDecoder().decode(AppPreferences.self, from: data)
    expect(!again.providers.isEnabled(.claudeWork), "a deliberate disable survives a reload")
    expect(!again.providers.menuBarVisible.contains(.claudeWork), "menu-bar choice survives")
    expect(!again.notifications.providers.contains(.claudeWork), "notification choice survives")
    expectEqual(again.providers.sanitizedOrder.first, .claudeWork, "user's move survives")
    expectEqual(again, prefs, "round trip is lossless")
}

func checkTolerantProviderDecoding() async throws {
    let blob = """
    {"enabled":["claude-pro","future-provider"],"order":["future-provider","claude-pro"],
    "customNames":["future-provider","X","claude-pro","Mine"],"menuBarVisible":["claude-pro"],
    "knownProviders":["claude-pro","future-provider"]}
    """
    let prefs = try JSONDecoder().decode(ProviderPreferences.self, from: Data(blob.utf8))
    expectEqual(prefs.enabled, [.claudePro], "unknown id dropped from enabled")
    expectEqual(prefs.order, [.claudePro], "unknown id dropped from order")
    expectEqual(prefs.displayName(for: .claudePro), "Mine", "known custom name kept")
    expectEqual(prefs.knownProviders, [.claudePro], "unknown id dropped from known set")
}

// MARK: Usage text

func checkWorkUsageTextParsesFable() async throws {
    let result = ClaudeUsageParser.parse(
        data: usageEnvelope(workUsageText),
        capturedAt: v15Now,
        now: v15Now,
        timeZone: TimeZone(identifier: "Asia/Jerusalem")!
    )
    guard case .success(let reading) = result else {
        expect(false, "Work /usage text parses (\(result))")
        return
    }
    expectEqual(reading.windows.map(\.id), ["claude.session", "claude.weekly", "claude.weekly.fable"],
                "session, weekly and Fable windows")
    let fable = reading.windows.first { $0.id == "claude.weekly.fable" }
    expectEqual(fable?.label, "Weekly · Fable", "Fable label")
    expectEqual(fable?.groupLabel, "Fable", "Fable gets its own group")
    expectClose(fable?.remainingFraction ?? -1, 0.99, "Fable remaining")
    expectNotNil(fable?.resetsAt, "Fable reset parsed")
}

// MARK: Account metadata

func checkMetadataEnterprise() async throws {
    let fetched = v15Now.addingTimeInterval(-120)
    guard let meta = ClaudeAccountMetadata.parse(enterpriseAccountFile(fetchedAt: fetched)) else {
        expect(false, "enterprise metadata parses")
        return
    }
    expectEqual(meta.planLabel, "Enterprise · Premium seat", "plan label from seat tier")
    expectEqual(meta.paidOverflow, .zeroCap, "extra usage on with a zero member cap")
    expect(!meta.paidOverflow.canBill, "a zero cap cannot bill")
    expectEqual(meta.scopedShares.first?.scope, "Fable", "Fable share")
    expectEqual(meta.scopedShares.first?.allowancePercentOfWeekly, 50, "Fable is 50 % of the weekly allowance")
    expectEqual(meta.preciseLimits.map(\.percent), [6.6, 1.9, 0.8], "precise percentages")
    expectEqual(meta.preciseLimits.last?.scope, "Fable", "scoped limit name")
    expectEqual(meta.usageFetchedAt.map { Int($0.timeIntervalSince1970) }, Int(fetched.timeIntervalSince1970), "fetch time")
    let rows = meta.detailRows(profile: workProfile(in: URL(fileURLWithPath: "/tmp/x")), now: v15Now)
    let text = rows.map { "\($0.label)=\($0.value)" }.joined(separator: "\n")
    expect(text.contains("Seat=Enterprise · Premium seat (enterprise_premium)"), "seat row")
    expect(text.contains("Usage credits=Enabled for the organisation, your monthly cap is 0"), "credits row")
    expect(text.contains("Fable allowance=Up to 50% of the weekly allowance"), "Fable row")
    expect(text.contains("usage fetched 2 min ago"), "metadata age row")
    expect(!rows.contains { $0.id == "claude.meta.mismatch" }, "no mismatch for an enterprise login")
    expect(!text.contains("@") && !text.contains("00000000-aaaa"), "no e-mail or identifier in rows")
    expect(!text.contains("secret prompt") && !text.contains("/Users/someone"), "no project data in rows")
}

func checkMetadataPro() async throws {
    let root: [String: Any] = [
        "oauthAccount": ["organizationType": "claude_pro", "seatTier": NSNull(), "hasExtraUsageEnabled": false,
                         "emailAddress": "x@example.com"],
        "cachedUsageUtilization": [
            "fetchedAtMs": v15Now.timeIntervalSince1970 * 1000,
            "utilization": [
                "extra_usage": ["is_enabled": false, "monthly_limit": NSNull()],
                "seven_day_breakdown": ["rows": [["key": "claude_code", "percent": 100], ["key": "chat", "percent": 0]]],
            ],
        ],
    ]
    let meta = ClaudeAccountMetadata.parse(root)
    expectEqual(meta?.planLabel, "Pro", "Pro label")
    expectEqual(meta?.paidOverflow, .off, "usage credits off")
    expectEqual(meta?.claudeCodeShareOfWeek, 100, "Claude Code share of the week")
    let max = ClaudeAccountMetadata.parse(["oauthAccount": ["organizationType": "claude_max",
                                                            "userRateLimitTier": "default_claude_max_20x"]])
    expectEqual(max?.planLabel, "Max 20x", "Max tier label")
    expectNil(ClaudeAccountMetadata.parse(["projects": [:]]), "no account → nil")
}

func checkMetadataOverflowVariants() async throws {
    func overflow(_ extra: [String: Any]) -> ClaudePaidOverflow? {
        ClaudeAccountMetadata.parse(enterpriseAccountFile(fetchedAt: v15Now, extra: extra))?.paidOverflow
    }
    expectEqual(overflow(["is_enabled": false]), .off, "disabled")
    expectEqual(overflow(["is_enabled": true, "monthly_limit": NSNull()]), .uncapped, "no cap")
    expectEqual(overflow(["is_enabled": true, "monthly_limit": 5000, "used_credits": 125, "currency": "USD", "decimal_places": 2]),
                .capped(limit: 50, used: 1.25, currency: "USD"), "minor units → $50.00 cap")
    expectEqual(overflow(["is_enabled": true, "monthly_limit": 5000, "spend_limit_reached": true]), .capReached, "cap reached")
    expect(overflow(["is_enabled": true, "monthly_limit": NSNull()])?.canBill == true, "uncapped can bill")
    let capped = ClaudeAccountMetadata.parse(enterpriseAccountFile(
        fetchedAt: v15Now, extra: ["is_enabled": true, "monthly_limit": 5000, "used_credits": 125]))!
    let row = capped.detailRows(profile: workProfile(in: URL(fileURLWithPath: "/tmp/x")), now: v15Now)
        .first { $0.id == "claude.meta.credits" }
    expect(row?.emphasis == true, "billable overflow is emphasised")
    expect(row?.value.contains("$50.00") == true && row?.value.contains("$1.25") == true, "amounts shown")
    expectEqual(ClaudeAccountMetadata.parse(["oauthAccount": [:]])?.paidOverflow, .unknown, "not fetched yet")
}

func checkMetadataMismatch() async throws {
    let personal: [String: Any] = ["oauthAccount": ["organizationType": "claude_pro"]]
    let meta = ClaudeAccountMetadata.parse(personal)!
    let profile = workProfile(in: URL(fileURLWithPath: "/tmp/x"))
    expect(meta.organizationMismatch(expected: profile.expectedOrganizationTypes), "personal login in Work profile")
    let rows = meta.detailRows(profile: profile, now: v15Now)
    expect(rows.first?.id == "claude.meta.mismatch" && rows.first?.emphasis == true, "mismatch row first and emphasised")
    let primary = ClaudeProfile.primary(
        cacheURL: URL(fileURLWithPath: "/dev/null"),
        probeWorkspaceURL: URL(fileURLWithPath: "/dev/null"),
        statusLineURL: URL(fileURLWithPath: "/dev/null")
    )
    expect(!meta.organizationMismatch(expected: primary.expectedOrganizationTypes), "personal profiles have no expectation")
}

func checkMetadataFileSafety() async throws {
    let dir = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(dir) }
    let file = dir.appendingPathComponent("account.json")
    expectNil(ClaudeAccountMetadata.read(from: file), "missing file → nil")
    try TestSupport.writeText("{ not json", to: file)
    expectNil(ClaudeAccountMetadata.read(from: file), "malformed file → nil")
    try TestSupport.writeJSON(enterpriseAccountFile(fetchedAt: v15Now), to: file)
    expectNotNil(ClaudeAccountMetadata.read(from: file), "regular file is read")
    let link = dir.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    expectNil(ClaudeAccountMetadata.read(from: link), "symlink rejected")
    let before = try Data(contentsOf: file)
    _ = ClaudeAccountMetadata.read(from: file)
    expectEqual(try Data(contentsOf: file), before, "account file never modified")
}

// MARK: History

private func liveSnapshot(observedAt: Date, used5h: Double, provenance: DataProvenance = .live,
                          health: ProviderHealth = .ok) -> ProviderSnapshot {
    ProviderSnapshot(
        id: .claudeWork,
        health: health,
        windows: [
            QuotaWindow(id: "claude.session", label: "5-hour", kind: .fiveHour, remainingFraction: 1 - used5h,
                        resetsAt: v15Now.addingTimeInterval(3600), windowDuration: 5 * 3600,
                        observedAt: observedAt, availability: .measured),
            QuotaWindow(id: "claude.weekly.fable", label: "Weekly · Fable", kind: .weekly, remainingFraction: 0.99,
                        resetsAt: v15Now.addingTimeInterval(86400), windowDuration: 7 * 86400,
                        observedAt: observedAt, availability: .measured, groupLabel: "Fable"),
        ],
        observedAt: observedAt,
        provenance: provenance,
        sourceSummary: "Claude Code local /usage · zero inference"
    )
}

func checkUsageHistoryRules() async throws {
    let dir = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(dir) }
    let history = ClaudeUsageHistory(directory: dir.appendingPathComponent("history"))
    let meta = ClaudeAccountMetadata.parse(enterpriseAccountFile(fetchedAt: v15Now.addingTimeInterval(30)))
    let t0 = v15Now
    expect(history.record(liveSnapshot(observedAt: t0, used5h: 0.07), profileKey: "work", metadata: meta, now: t0),
           "first live observation recorded")
    expect(!history.record(liveSnapshot(observedAt: t0, used5h: 0.07), profileKey: "work", metadata: meta, now: t0),
           "same observation not re-recorded")
    expect(!history.record(liveSnapshot(observedAt: t0.addingTimeInterval(900), used5h: 0.07), profileKey: "work",
                           metadata: nil, now: t0), "unchanged values within an hour skipped")
    expect(history.record(liveSnapshot(observedAt: t0.addingTimeInterval(1200), used5h: 0.09), profileKey: "work",
                          metadata: nil, now: t0), "changed values recorded")
    expect(history.record(liveSnapshot(observedAt: t0.addingTimeInterval(1200 + 3600), used5h: 0.09), profileKey: "work",
                          metadata: nil, now: t0), "hourly heartbeat recorded")
    expect(!history.record(liveSnapshot(observedAt: t0.addingTimeInterval(9000), used5h: 0.2, provenance: .cached),
                           profileKey: "work", metadata: nil, now: t0), "cached readings never recorded")
    expect(!history.record(liveSnapshot(observedAt: t0.addingTimeInterval(9000), used5h: 0.2, health: .stale),
                           profileKey: "work", metadata: nil, now: t0), "stale readings never recorded")

    let restarted = ClaudeUsageHistory(directory: dir.appendingPathComponent("history"))
    expect(!restarted.record(liveSnapshot(observedAt: t0.addingTimeInterval(1200), used5h: 0.5), profileKey: "work",
                             metadata: nil, now: t0), "after a restart an older observation is skipped")

    let text = try String(contentsOf: history.fileURL(profileKey: "work"), encoding: .utf8)
    let lines = text.split(separator: "\n")
    expectEqual(lines.count, 3, "three lines written")
    let first = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as! [String: Any]
    expectEqual(first["profile"] as? String, "work", "profile key")
    let windows = first["windows"] as? [[String: Any]] ?? []
    expectEqual(windows.map { $0["id"] as? String ?? "" }, ["claude.session", "claude.weekly.fable"], "window ids")
    expectEqual(windows.first?["used_pct"] as? Double, 7, "used percentage")
    expectEqual((first["precise"] as? [[String: Any]])?.count, 3, "precise rows when fetched within 5 min")
    let second = try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as! [String: Any]
    expectNil(second["precise"], "no precise rows without metadata")
    let forbidden = ["@", "accountUuid", "email", "session_id", "transcript", "/Users/", "token"]
    expect(!forbidden.contains { text.contains($0) }, "no identifiers, paths or credentials in history")
    let attributes = try FileManager.default.attributesOfItem(atPath: history.fileURL(profileKey: "work").path)
    expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "history file is 0600")
}

// MARK: Provider integration

func checkWorkProviderIntegration() async throws {
    let dir = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(dir) }
    let profile = workProfile(in: dir)
    let accountFile = dir.appendingPathComponent("account.json")
    try TestSupport.writeJSON(enterpriseAccountFile(fetchedAt: v15Now.addingTimeInterval(-60)), to: accountFile)
    guard case .success(let reading) = ClaudeUsageParser.parse(
        data: usageEnvelope(workUsageText), capturedAt: v15Now, now: v15Now,
        timeZone: TimeZone(identifier: "Asia/Jerusalem")!) else {
        expect(false, "fixture parses")
        return
    }
    let history = ClaudeUsageHistory(directory: dir.appendingPathComponent("history"))
    let provider = ClaudeLiveProvider(
        id: .claudeWork,
        profile: profile,
        controllerStateURL: dir.appendingPathComponent("missing-state.json"),
        source: FixedClaudeSource(.success(reading)),
        circuitBreaker: ClaudeLiveCircuitBreaker(),
        probeWorkspaceURL: dir.appendingPathComponent("probe"),
        accountMetadataURL: accountFile,
        usageHistory: history
    )
    let snapshot = await provider.snapshot(now: v15Now)
    expectEqual(snapshot.id, .claudeWork, "snapshot id")
    expectEqual(snapshot.title, "Claude Work", "title")
    expectEqual(snapshot.health, .ok, "live")
    expectEqual(snapshot.subtitle, "Enterprise · Premium seat", "subtitle from account metadata")
    expectEqual(snapshot.windows.map(\.id), ["claude.session", "claude.weekly", "claude.weekly.fable"], "three windows")
    let ids = Set(snapshot.details.map(\.id))
    expect(ids.isSuperset(of: ["claude.profile", "claude.subscription", "claude.meta.seat", "claude.meta.credits",
                               "claude.meta.share.fable"]), "profile and metadata rows present")
    expect(!snapshot.details.contains { $0.value.contains("controller") }, "Work never uses the OpenCode controller")
    expect(FileManager.default.fileExists(atPath: history.fileURL(profileKey: "work").path), "history written")

    // Without the opt-in URLs the provider behaves exactly as before.
    let plain = ClaudeLiveProvider(
        id: .claudeWork, profile: profile,
        controllerStateURL: dir.appendingPathComponent("missing-state.json"),
        source: FixedClaudeSource(.success(reading)),
        circuitBreaker: ClaudeLiveCircuitBreaker(),
        probeWorkspaceURL: dir.appendingPathComponent("probe2")
    )
    let plainSnapshot = await plain.snapshot(now: v15Now)
    expect(!plainSnapshot.details.contains { $0.id.hasPrefix("claude.meta.") }, "no metadata rows unless configured")
    expectEqual(plainSnapshot.subtitle, "Enterprise", "static plan label without metadata")
}

func checkWorkPathsAndLaunch() async throws {
    let dir = try TestSupport.makeTempDirectory()
    defer { TestSupport.remove(dir) }
    let paths = QuotaPaths(
        availabilityState: dir.appendingPathComponent("a"), budget: dir.appendingPathComponent("b"),
        policy: dir.appendingPathComponent("p"), antigravityState: dir.appendingPathComponent("g"),
        codexSessions: dir.appendingPathComponent("c"),
        claudeLiveCache: dir.appendingPathComponent("claude-usage.json")
    )
    let caches = [paths.claudeLiveCache, paths.claudeSecondaryCache, paths.claudeWorkCache].map(\.path)
    expectEqual(Set(caches).count, 3, "three distinct caches")
    expectEqual(paths.claudeWorkCache.lastPathComponent, "claude-usage-work.json", "Work cache name")
    expectEqual(paths.claudeWorkProbeWorkspace.lastPathComponent, "claude-probe-work", "Work workspace name")
    expect(paths.claudeWorkCache.path.hasPrefix(dir.path) && paths.claudeHistoryDirectory.path.hasPrefix(dir.path),
           "injected paths stay in the temp directory")

    let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
    let script = ClaudeLaunchCommand.script(
        profile: .work, executable: URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
        workingDirectory: URL(fileURLWithPath: "/Users/test/My Project", isDirectory: true), home: home)
    expect(script.contains("exec env CLAUDE_CONFIG_DIR='/Users/test/.claude-work' '/opt/homebrew/bin/claude'"),
           "Work launch sets its own config dir")
    expect(!script.contains("-u CLAUDE_CONFIG_DIR") && !script.contains("/usage"), "no unset, no prompt")
    expectEqual(ClaudeLaunchProfile.work.providerID, .claudeWork, "launch profile maps to provider")
    expectEqual(ClaudeLaunchProfile.work.alias, "claudework", "alias documented")
    expectEqual(ClaudeLaunchProfile.allCases.map(\.title), ["Claude 1", "Claude 2", "Claude Work"], "three launch profiles")
    let profile = ClaudeProfile.work(cacheURL: paths.claudeWorkCache, probeWorkspaceURL: paths.claudeWorkProbeWorkspace,
                                     statusLineURL: dir.appendingPathComponent("statusline/work.json"), home: home)
    expectEqual(profile.environmentConfigDirectory?.path, "/Users/test/.claude-work", "probe env points at Work dir")
    expectEqual(profile.configFileURL.path, "/Users/test/.claude-work/.claude.json", "own account file")
    expect(!profile.usesControllerFallback, "no controller fallback")
    expectNil(profile.listPriceUSDPerMonth, "no invented list price")
    let env = ClaudeCLIProbe.childEnvironment(configDirectory: profile.environmentConfigDirectory)
    expectEqual(env["CLAUDE_CONFIG_DIR"], "/Users/test/.claude-work", "child environment attributes the probe")
}

func checkListPriceFormat() async throws {
    let profile = ClaudeProfile.primary(
        cacheURL: URL(fileURLWithPath: "/dev/null"),
        probeWorkspaceURL: URL(fileURLWithPath: "/dev/null"),
        statusLineURL: URL(fileURLWithPath: "/dev/null")
    )
    let row = profile.accountDetails.first { $0.id == "claude.subscription" }
    expectEqual(row?.value, "$20.00 / month · list price", "list price without a stray space")
}

/// Claude Code 2.1.357 (23 Dec 2026) adds progress segments before "resets"; as an Enterprise seat shows them.
func checkUsageTextWithProgressSegments() async throws {
    let text = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 21% used · 2h 9m of 5h · resets Dec 23 at 4:40pm (Asia/Jerusalem)
    Current week (all models): 4% used · day 7 of 7 · resets Dec 23 at 11pm (Asia/Jerusalem)
    Current week (Fable): 7% used · resets Dec 23 at 11pm (Asia/Jerusalem)
    """
    guard case .success(let reading) = ClaudeUsageParser.parse(
        data: usageEnvelope(text), capturedAt: v15Now, now: v15Now,
        timeZone: TimeZone(identifier: "Asia/Jerusalem")!) else {
        expect(false, "2.1.357 /usage text parses")
        return
    }
    expectEqual(reading.windows.map(\.id), ["claude.session", "claude.weekly", "claude.weekly.fable"],
                "session, weekly and Fable all parsed despite progress segments")
    expectClose(reading.windows[0].remainingFraction ?? -1, 0.79, "session used 21 %")
    expectClose(reading.windows[1].remainingFraction ?? -1, 0.96, "weekly used 4 %")
    expectEqual(reading.windows[0].resetText, "Dec 23 at 4:40pm (Asia/Jerusalem)", "reset text excludes the progress segment")
    expectNotNil(reading.windows[1].resetsAt, "weekly reset parsed")
    expectEqual(reading.windows[2].groupLabel, "Fable", "Fable keeps its own group")
}
