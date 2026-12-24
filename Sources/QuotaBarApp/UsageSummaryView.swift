import AppKit
import SwiftUI
import QuotaCore

/// On-demand usage summary fed by the local Observatory. Compact and fixed
/// size. Fetches once per open (via `.task` when the view appears); no
/// background polling, no fetch at app launch.
struct UsageSummaryView: View {
    @State private var status: ObservatoryStatus?
    private let liveFetch: Bool

    init(liveFetch: Bool = true) {
        _status = State(initialValue: nil)
        self.liveFetch = liveFetch
    }

    private init(status: ObservatoryStatus) {
        _status = State(initialValue: status)
        self.liveFetch = false
    }

    /// Preview support: inject a fixed status and skip fetching.
    static func preview(status: ObservatoryStatus) -> UsageSummaryView {
        UsageSummaryView(status: status)
    }

    var body: some View {
        Group {
            if let status {
                content(for: status)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading Observatory…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        // Padding must sit inside the fixed canvas, otherwise the content is
        // 392×272 inside a 360×240 window and the right/bottom edges clip.
        .padding(16)
        .frame(width: 360, height: 240)
        .task {
            guard liveFetch else { return }
            status = await ObservatoryClient().fetch()
        }
    }

    @ViewBuilder
    private func content(for status: ObservatoryStatus) -> some View {
        switch status {
        case .available(let summary):
            available(summary)
        case .offline:
            message(
                title: "Observatory offline",
                hint: "python -m opencode_observatory serve"
            )
        case .unsupported:
            message(
                title: "Observatory returned an unexpected response",
                hint: nil
            )
        }
    }

    // MARK: - Available

    private func available(_ s: ObservatorySummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(recordedText(s))
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .accessibilityLabel("Recorded spend \(recordedText(s))")

            if let estimated = s.estimatedCostUSD {
                Text("estimated \(money(estimated))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Estimated spend \(money(estimated))")
            }

            Divider()

            infoRow(label: "Context", value: tokensText(s.promptTokens))
            if let efficiency = s.cacheEfficiency {
                infoRow(label: "Cache efficiency", value: percent(efficiency))
            }

            Spacer(minLength: 0)

            HStack {
                Button("Open Observatory") {
                    NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8000")!)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Open the local Observatory server")
                .accessibilityLabel("Open Observatory")
                Spacer(minLength: 0)
                Text(s.rangeLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .accessibilityLabel("\(label) \(value)")
        }
    }

    // MARK: - Offline / unsupported

    private func message(title: String, hint: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            if let hint {
                Text(hint)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityLabel(hint)
            }
            Spacer(minLength: 0)
            Button("Open Observatory") {
                NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8000")!)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Open the local Observatory server")
            .accessibilityLabel("Open Observatory")
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Formatting

    private func money(_ value: Decimal?) -> String {
        QuotaFormat.money(value, code: "USD")
    }

    private func recordedText(_ s: ObservatorySummary) -> String {
        guard let recorded = s.recordedCostUSD else { return "No recorded spend" }
        return "\(money(recorded)) recorded"
    }

    private func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    /// Compact token count, e.g. "2.65B prompt tokens".
    private func tokensText(_ count: Int64) -> String {
        let raw = Double(count)
        let (value, suffix): (Double, String)
        if raw >= 1e9 {
            value = raw / 1e9; suffix = "B"
        } else if raw >= 1e6 {
            value = raw / 1e6; suffix = "M"
        } else if raw >= 1e3 {
            value = raw / 1e3; suffix = "K"
        } else {
            value = raw; suffix = ""
        }
        let digits = value >= 100 ? "%.0f" : "%.2f"
        return "\(String(format: digits, value))\(suffix) prompt tokens"
    }
}
