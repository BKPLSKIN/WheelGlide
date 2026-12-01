import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WheelGlideCore

struct LiveTelemetryView: View {
    @ObservedObject var controller: ScrollEngineController

    private static let traceDurationSeconds: Double = 3.0

    @State private var recordingStartedAt: Date? = nil
    @State private var remainingSeconds: Double = 3.0
    @State private var didCopyTraceRecently: Bool = false
    @State private var saveErrorMessage: String? = nil
    @State private var isRecordingPulseActive: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            countersBar
            Divider()
            sampleListArea
            Divider()
            diagnosticTracePanel
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))
        .onChange(of: controller.isRecordingTrace) { _, isRecording in
            if isRecording {
                recordingStartedAt = Date()
                remainingSeconds = Self.traceDurationSeconds
                didCopyTraceRecently = false
                saveErrorMessage = nil
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    isRecordingPulseActive = true
                }
            } else {
                isRecordingPulseActive = false
                recordingStartedAt = nil
                remainingSeconds = 0
            }
        }
        .task(id: controller.isRecordingTrace) {
            guard controller.isRecordingTrace else { return }
            let start = recordingStartedAt ?? Date()
            while !Task.isCancelled && controller.isRecordingTrace {
                let elapsed = Date().timeIntervalSince(start)
                remainingSeconds = max(0, Self.traceDurationSeconds - elapsed)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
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

    // MARK: - 3 秒脱敏事件轨迹录制导出面板

    private var diagnosticTracePanel: some View {
        let canRecord = controller.isTapRunning && controller.isAccessibilityTrusted
        let traceJSON = controller.lastRecordedTraceJSON

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.badge.magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.isRecordingTrace ? .red : Color.accentColor)

                Text(L10n.tr("telemetry.trace.section_title"))
                    .font(.subheadline.weight(.semibold))

                Spacer()

                if !controller.isRecordingTrace, traceJSON != nil {
                    Button {
                        beginTraceRecording()
                    } label: {
                        Label(L10n.tr("telemetry.trace.re_record_button"), systemImage: "record.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canRecord)
                }
            }

            if controller.isRecordingTrace {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 9, height: 9)
                            .scaleEffect(isRecordingPulseActive ? 1.25 : 0.85)
                            .opacity(isRecordingPulseActive ? 1.0 : 0.45)

                        Text(L10n.format("telemetry.trace.recording_status_fmt", remainingSeconds))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.red)

                        Spacer()

                        Button {
                            controller.stopTraceRecordingEarly()
                        } label: {
                            Label(L10n.tr("telemetry.trace.stop_early"), systemImage: "stop.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    if remainingSeconds > 0.05 {
                        ProgressView(
                            value: max(0, min(Self.traceDurationSeconds - remainingSeconds, Self.traceDurationSeconds)),
                            total: Self.traceDurationSeconds
                        )
                        .tint(.red)
                        .controlSize(.small)
                    } else {
                        ProgressView()
                            .tint(.red)
                            .controlSize(.small)
                    }

                    Text(L10n.tr("telemetry.trace.recording_hint"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .background(
                    Color.red.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.32), lineWidth: 1)
                )
            } else if let traceJSON, !traceJSON.isEmpty {
                let sizeText = MouseFormatting.byteSizeSummary(utf8ByteCount: traceJSON.utf8.count)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Text(L10n.format("telemetry.trace.ready_fmt", sizeText))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                    }

                    VStack(spacing: 6) {
                        Button {
                            copyTraceJSONToPasteboard(traceJSON)
                        } label: {
                            Label(
                                didCopyTraceRecently
                                    ? L10n.tr("telemetry.trace.copied_feedback")
                                    : L10n.tr("telemetry.trace.copy_json"),
                                systemImage: didCopyTraceRecently ? "checkmark" : "doc.on.doc"
                            )
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(didCopyTraceRecently ? .green : .accentColor)
                        .controlSize(.small)

                        Button {
                            saveTraceJSONToFile(traceJSON)
                        } label: {
                            Label(
                                L10n.tr("telemetry.trace.save_json"),
                                systemImage: "square.and.arrow.down"
                            )
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else {
                Button {
                    beginTraceRecording()
                } label: {
                    Label(
                        L10n.tr("telemetry.trace.record_button"),
                        systemImage: "record.circle"
                    )
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canRecord)

                if !canRecord {
                    Text(L10n.tr("telemetry.trace.inactive_hint"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let saveErrorMessage, !saveErrorMessage.isEmpty {
                Text(saveErrorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text(L10n.tr("telemetry.trace.privacy_note"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.85))
    }

    private func beginTraceRecording() {
        didCopyTraceRecently = false
        saveErrorMessage = nil
        recordingStartedAt = Date()
        remainingSeconds = Self.traceDurationSeconds
        controller.startTraceRecording(durationSeconds: Self.traceDurationSeconds)
    }

    private func copyTraceJSONToPasteboard(_ json: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        didCopyTraceRecently = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            didCopyTraceRecently = false
        }
    }

    private func saveTraceJSONToFile(_ json: String) {
        let panel = NSSavePanel()
        panel.title = L10n.tr("telemetry.trace.save_panel_title")
        panel.message = L10n.tr("telemetry.trace.save_panel_message")
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "wheelglide-trace.json"

        if panel.runModal() == .OK, let destinationURL = panel.url {
            do {
                try Data(json.utf8).write(to: destinationURL, options: [.atomic])
                saveErrorMessage = nil
            } catch {
                saveErrorMessage = L10n.format("telemetry.trace.save_error_fmt", error.localizedDescription)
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

        if sample.emittedPixelsY != 0 && sample.emittedPixelsX != 0 {
            return L10n.format(
                "telemetry.delta.processed_xy",
                MouseFormatting.signedInt(sample.rawPointDeltaY),
                MouseFormatting.signedInt(sample.rawPointDeltaX),
                MouseFormatting.signedPixels(sample.emittedPixelsY),
                MouseFormatting.signedPixels(sample.emittedPixelsX)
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
