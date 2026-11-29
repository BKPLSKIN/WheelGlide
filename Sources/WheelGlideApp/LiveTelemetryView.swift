import WheelGlideCore
import SwiftUI

struct LiveTelemetryView: View {
    @ObservedObject var controller: ScrollEngineController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            countersBar
            Divider()
            sampleListArea
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.isTelemetryEnabled ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)

                Text(L10n.tr("telemetry.title"))
                    .font(.headline)

                Spacer()

                Button {
                    controller.clearTelemetry()
                } label: {
                    Label(L10n.tr("telemetry.clear"), systemImage: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(
                    controller.recentSamples.isEmpty
                        && controller.interceptedEventCount == 0
                        && controller.passedThroughEventCount == 0
                )
            }

            Text(L10n.tr("telemetry.subtitle"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
    }

    private var countersBar: some View {
        HStack(spacing: 10) {
            counterTile(
                title: L10n.tr("telemetry.counter.intercepted"),
                value: controller.interceptedEventCount,
                tint: .accentColor
            )
            counterTile(
                title: L10n.tr("telemetry.counter.passthrough"),
                value: controller.passedThroughEventCount,
                tint: .teal
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func counterTile(title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.system(.title3, design: .monospaced).weight(.bold))
                .foregroundStyle(tint)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var sampleListArea: some View {
        if controller.recentSamples.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 30))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(L10n.tr("telemetry.empty.title"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(L10n.tr("telemetry.empty.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        } else {
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(controller.recentSamples) { sample in
                        TelemetrySampleRow(sample: sample)
                    }
                }
                .padding(12)
            }
        }
    }
}

private struct TelemetrySampleRow: View {
    let sample: ScrollTelemetrySample

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                sourceBadge
                Spacer()
                Text(formattedTimestamp)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                Text(deltaDescription)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)

                Spacer()

                if !sample.isContinuousPassThrough && !sample.wasExcludedApp {
                    Text(String(format: "%.1f ticks/s", sample.ticksPerSecond))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }

            HStack(spacing: 6) {
                if !sample.isContinuousPassThrough && !sample.wasExcludedApp {
                    Text(MouseFormatting.modeCardTitle(for: sample.activeMode))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                if let bundleID = sample.frontmostBundleID, !bundleID.isEmpty {
                    Text("· \(bundleID)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var sourceBadge: some View {
        let (label, color): (String, Color) = {
            if sample.isContinuousPassThrough {
                return (L10n.tr("telemetry.badge.continuous"), .teal)
            }
            if sample.wasExcludedApp {
                return (L10n.tr("telemetry.badge.excluded"), .orange)
            }
            return (L10n.tr("telemetry.badge.processed"), .accentColor)
        }()

        return Text(label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var borderColor: Color {
        if sample.isContinuousPassThrough {
            return Color.teal.opacity(0.22)
        }
        if sample.wasExcludedApp {
            return Color.orange.opacity(0.25)
        }
        return Color.accentColor.opacity(0.22)
    }

    private var deltaDescription: String {
        if sample.isContinuousPassThrough {
            if sample.rawPointDeltaX != 0 && sample.rawPointDeltaY == 0 {
                return L10n.format(
                    "telemetry.delta.continuous_x",
                    MouseFormatting.signedInt(sample.rawPointDeltaX)
                )
            }
            return L10n.format(
                "telemetry.delta.continuous_y",
                MouseFormatting.signedInt(sample.rawPointDeltaY)
            )
        }

        if sample.wasExcludedApp {
            if sample.rawPointDeltaY == 0 && sample.rawPointDeltaX != 0 {
                return L10n.format(
                    "telemetry.delta.excluded_x",
                    MouseFormatting.signedInt(sample.rawPointDeltaX)
                )
            }
            if sample.rawPointDeltaY != 0 && sample.rawPointDeltaX != 0 {
                return L10n.format(
                    "telemetry.delta.excluded_xy",
                    MouseFormatting.signedInt(sample.rawPointDeltaY),
                    MouseFormatting.signedInt(sample.rawPointDeltaX)
                )
            }
            return L10n.format(
                "telemetry.delta.excluded_y",
                MouseFormatting.signedInt(sample.rawPointDeltaY)
            )
        }

        if sample.emittedPixelsX != 0 && sample.emittedPixelsY == 0 {
            let raw = sample.rawPointDeltaX != 0 ? sample.rawPointDeltaX : sample.rawPointDeltaY
            return L10n.format(
                "telemetry.delta.processed_x",
                MouseFormatting.signedInt(raw),
                MouseFormatting.signedPixels(sample.emittedPixelsX)
            )
        }

        return L10n.format(
            "telemetry.delta.processed_y",
            MouseFormatting.signedInt(sample.rawPointDeltaY),
            MouseFormatting.signedPixels(sample.emittedPixelsY)
        )
    }

    private var formattedTimestamp: String {
        sample.timestamp.formatted(
            .dateTime
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
                .second(.twoDigits)
                .secondFraction(.fractional(3))
        )
    }
}
