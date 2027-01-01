import Foundation
import Darwin

let checks: [(String, () async throws -> Void)] = [
    // Claude
    ("claude/fresh", checkClaudeFresh),
    ("claude/utilization-boundaries", checkClaudeUtilizationZeroAndOne),
    ("claude/out-of-range", checkClaudeOutOfRangeUtilization),
    ("claude/stale", checkClaudeStale),
    ("claude/stale-reset-passed", checkClaudeStaleResetPassed),
    ("claude/older-than-six-hours", checkClaudeOlderThanSixHours),
    ("claude/controller-note", checkClaudeControllerNote),
    ("claude/missing-claude-object", checkClaudeMissingClaudeObject),
    ("claude/missing-file", checkClaudeMissingFile),
    ("claude/malformed-json", checkClaudeMalformedJSON),

    // Claude live /usage
    ("claude/live-active-inactive", checkClaudeLiveParsesActiveAndInactive),
    ("claude/live-multiple-weekly", checkClaudeLiveMultipleWeeklyGrouping),
    ("claude/live-session-no-reset", checkClaudeLiveSessionMeasuredWithoutReset),
    ("claude/reset-parse-rollover", checkClaudeResetParsingAndRollover),
    ("claude/reset-unparseable", checkClaudeLiveUnparseableResetFallsBackToRawText),
    ("claude/circuit-breaker", checkClaudeLiveCircuitBreakerStopsPolling),
    ("claude/validation-violations", checkClaudeUsageValidationViolations),
    ("claude/validation-strict-types", checkClaudeUsageValidationStrictTypes),
    ("claude/cache-fallback", checkClaudeLiveCacheFallback),
    ("claude/stale-cache-controller", checkClaudeLiveStaleCacheFallsBackToController),
    ("claude/controller-badge", checkClaudeLiveControllerBadgeDoesNotHideLiveValues),
    ("claude/probe-classifier-fail-closed", checkClaudeProbeClassifierFailClosed),
    ("claude/timeout-trips", checkClaudeTimeoutTripsAndStopsPolling),
    ("claude/launch-failure-no-trip", checkClaudeLaunchFailureDoesNotTrip),
    ("claude/gate-single-flight", checkClaudeGateSingleFlight),
    ("claude/cli-process-classification", checkClaudeCLIProbeProcessClassification),

    // Antigravity
    ("antigravity/both-pools", checkAntigravityBothPools),
    ("antigravity/missing-pool", checkAntigravityMissingPool),
    ("antigravity/stale", checkAntigravityStale),
    ("antigravity/stale-reset-passed", checkAntigravityStaleResetPassed),
    ("antigravity/partial-buckets", checkAntigravityPartialBuckets),
    ("antigravity/missing-file", checkAntigravityMissingFile),
    ("antigravity/manual-force-bypass", checkAntigravityManualForceBypassesCache),
    ("antigravity/poll-error-diagnostic", checkAntigravityPollErrorDiagnostic),
    ("antigravity/account-details-dedupe", checkAntigravityAccountDetailsDedupe),

    // Gemini API ledger
    ("budget/normal", checkBudgetNormal),
    ("budget/reservations", checkBudgetReservations),
    ("budget/array-reservations", checkBudgetArrayReservations),
    ("budget/missing-reservations", checkBudgetMissingReservations),
    ("budget/null-reservations", checkBudgetNullReservations),
    ("budget/empty-reservations", checkBudgetEmptyReservations),
    ("budget/malformed-reservations", checkBudgetMalformedReservations),
    ("budget/unexpected-reservations", checkBudgetUnexpectedReservationShape),
    ("budget/month-label", checkBudgetMonthLabel),
    ("budget/missing-file", checkBudgetMissingFile),
    ("budget/malformed", checkBudgetMalformed),
    ("budget/without-policy", checkBudgetWithoutPolicy),
    ("budget/missing-spent", checkBudgetMissingSpent),
    ("budget/non-numeric-spent", checkBudgetNonNumericSpent),
    ("budget/bad-reservation-entry", checkBudgetBadReservationEntry),
    ("budget/incomplete-policy", checkBudgetPolicyIncomplete),
    ("budget/spendable-pools", checkBudgetSpendablePools),
    ("budget/pool-reservations", checkBudgetPoolReservations),
    ("budget/missing-reservations-spendable", checkBudgetMissingReservationsHasNoSpendable),
    ("budget/unattributed-reservation", checkBudgetUnattributedReservation),
    ("budget/unrecognized-pool-reservation", checkBudgetUnrecognizedPoolReservation),

    // Codex / OpenAI
    ("codex/parse-live", checkCodexParsesRateLimits),
    ("codex/missing-secondary", checkCodexMissingSecondary),
    ("codex/snake-case", checkCodexSnakeCase),
    ("codex/auth-markers", checkCodexAuthMarkers),
    ("codex/json-rpc-auth-error", checkCodexJSONRPCErrorAuth),
    ("codex/json-rpc-other-error", checkCodexOtherJSONRPCError),
    ("codex/missing-rate-limits", checkCodexMissingRateLimits),
    ("codex/cache-round-trip", checkCodexCacheRoundTrip),
    ("codex/cache-missing-malformed", checkCodexCacheMissingOrMalformed),
    ("codex/live-writes-cache", checkCodexLiveWritesCacheAndFallback),
    ("codex/no-session-dependency", checkCodexNoSessionDependency),
    ("codex/live-snapshot", checkCodexLiveSnapshot),
    ("codex/weekly-only", checkCodexWeeklyOnly),
    ("codex/controller-note", checkCodexControllerNote),
    ("codex/old-cache", checkCodexOldCache),
    ("codex/expired-cache", checkCodexExpiredCache),
    ("codex/expired-live", checkCodexExpiredLive),
    ("codex/auth-no-cache", checkCodexAuthNoCache),
    ("codex/failure-no-cache", checkCodexFailureNoCache),
    ("codex/dynamic-limits", checkCodexDynamicLimitsAndResetCredits),
    ("codex/dynamic-windows", checkCodexDynamicLimitWindows),
    ("codex/limits-only", checkCodexLimitsOnlyResponseAccepted),
    ("codex/old-cache-new-fields", checkCodexOldCacheDecodesWithoutNewFields),
    ("codex/multi-limit-cache", checkCodexMultiLimitCacheRoundTrip),
    ("codex/single-named-limit", checkCodexSingleNamedLimitKeepsNoGroup),

    // Aggregator
    ("aggregator/paths", checkQuotaPathsLive),
    ("aggregator/order", checkAggregatorOrderAndCompleteness),
    ("aggregator/failure-isolation", checkAggregatorFailureIsolation),
    ("aggregator/codex-failure-isolation", checkAggregatorCodexFailureIsolation),
    ("aggregator/incremental-publishing", checkAggregatorPublishesIncrementally),
    ("aggregator/provider-timeout", checkAggregatorProviderTimeout),

    // Display-time freshness
    ("freshness/measured-window-helper", checkFreshMeasuredWindowHelper),
    ("freshness/thresholds", checkFreshnessThresholds),
    ("freshness/fresh-ok", checkFreshnessFreshOK),
    ("freshness/aging-stale", checkFreshnessAgingStale),
    ("freshness/reset-partial", checkFreshnessResetCrossingPartial),
    ("freshness/reset-all", checkFreshnessResetCrossingAll),
    ("freshness/cached-stale", checkFreshnessCachedStillStale),
    ("freshness/cached-expired", checkFreshnessCachedExpiredCleared),
    ("freshness/ledger-unaffected", checkFreshnessLedgerUnaffected),
    ("freshness/window-metadata", checkFreshnessPreservesWindowMetadata),

    // DeepSeek
    ("deepseek/unavailable", checkDeepSeekUnavailable),
    ] + v12ClaudeChecks() + v12DataChecks() + claudeAccountChecks() + v14LogicChecks() + v15WorkChecks() + v20Checks() + v21Checks()

for (name, check) in checks {
    let failuresBefore = failureCount
    print("== \(name)")
    do {
        try await check()
    } catch {
        expect(false, "unexpected error: \(error)")
    }
    print(failureCount == failuresBefore ? "PASS \(name)" : "FAIL \(name)")
}

print("\(checkCount) checks, \(failureCount) failures")
if failureCount == 0 {
    print("PASS")
    exit(0)
} else {
    print("FAIL")
    exit(1)
}
