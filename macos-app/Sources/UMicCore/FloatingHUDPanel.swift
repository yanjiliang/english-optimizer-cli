import AppKit
import Combine
import SwiftUI

/// Borderless non-activating panel that never lets AppKit clamp it back onto the primary display
/// when positioned on secondary / vertical / negative-coordinate monitors.
private final class NonClampingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }
}

@MainActor
public final class FloatingHUDController {
    private let coordinator: VoiceCoordinator
    private let panel: NonClampingHUDPanel
    private let hostingView: NSHostingView<FloatingHUDContentView>
    private var cancellable: AnyCancellable?
    private var lockedScreen: NSScreen?

    public init(coordinator: VoiceCoordinator) {
        self.coordinator = coordinator
        let contentView = FloatingHUDContentView(coordinator: coordinator, state: .hidden)
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.autoresizingMask = [.width, .height]
        self.hostingView = hostingView

        let panel = NonClampingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 64),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isMovableByWindowBackground = false
        panel.contentView = hostingView

        self.panel = panel

        // Observe discrete phase changes only (recording timer & waveform animate inside SwiftUI without moving the panel)
        self.cancellable = coordinator.$hudState
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.applyPhase(state)
            }
    }

    private func applyPhase(_ state: HUDState) {
        if case .hidden = state {
            lockedScreen = nil
            hostingView.rootView = FloatingHUDContentView(coordinator: coordinator, state: .hidden)
            panel.orderOut(nil)
            return
        }

        // Lock target screen at the start of a HUD session so the pill never jumps between monitors mid-session
        if lockedScreen == nil {
            lockedScreen = resolveTargetScreen()
        } else if case .recording = state {
            // Fresh recording always re-evaluates the focused window / cursor screen
            lockedScreen = resolveTargetScreen()
        }

        switch state {
        case .result, .error:
            panel.ignoresMouseEvents = false
        default:
            panel.ignoresMouseEvents = true
        }

        // Push the new state synchronously into the rootView before measuring so fittingSize is exact
        hostingView.rootView = FloatingHUDContentView(coordinator: coordinator, state: state)

        let screen = lockedScreen ?? resolveTargetScreen()
        let maxAllowedWidth = min(520, max(280, (screen?.visibleFrame.width ?? 1200) - 48))

        hostingView.frame = NSRect(x: 0, y: 0, width: maxAllowedWidth, height: 240)
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = max(260, min(maxAllowedWidth, ceil(fitting.width)))
        let height = max(56, min(230, ceil(fitting.height)))

        if let screen {
            let visible = screen.visibleFrame
            let rawX = visible.midX - width / 2
            let minX = visible.minX + 16
            let maxX = max(minX, visible.maxX - width - 16)
            let clampedX = round(min(max(rawX, minX), maxX))

            let bottomInset: CGFloat = visible.height > 1600 ? 72 : 44
            let rawY = visible.minY + bottomInset
            let clampedY = round(min(rawY, visible.maxY - height - 16))

            let targetFrame = NSRect(x: clampedX, y: clampedY, width: width, height: height)
            panel.setFrame(targetFrame, display: true)
            hostingView.frame = NSRect(origin: .zero, size: targetFrame.size)
        } else {
            let size = NSSize(width: width, height: height)
            panel.setContentSize(size)
            hostingView.frame = NSRect(origin: .zero, size: size)
        }

        panel.orderFrontRegardless()
    }

    private func resolveTargetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return NSScreen.main }
        let frames = screens.map(\.frame)
        if let idx = AppContextDetector.pickScreenIndex(
            windowFrameCocoa: coordinator.hudTargetWindowFrame,
            mouseLocation: NSEvent.mouseLocation,
            screenFrames: frames
        ) {
            return screens[idx]
        }
        return NSScreen.main ?? screens.first
    }
}

struct FloatingHUDContentView: View {
    @ObservedObject var coordinator: VoiceCoordinator
    let state: HUDState

    var body: some View {
        Group {
            switch state {
            case .hidden:
                EmptyView()

            case .recording(let mode, let appName):
                RecordingPillView(
                    coordinator: coordinator,
                    mode: mode,
                    appName: appName
                )

            case .transcribing(let mode, _):
                processingPill(
                    mode: mode,
                    title: "Transcribing locally...",
                    subtitle: nil
                )

            case .optimizing(let mode, let transcript):
                processingPill(
                    mode: mode,
                    title: "Translating...",
                    subtitle: transcript
                )

            case .result(let record):
                resultCard(record: record)

            case .error(let message):
                errorCard(message: message)
            }
        }
        .padding(8)
    }

    private func processingPill(
        mode: OptimizationMode,
        title: String,
        subtitle: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .colorScheme(.dark)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                Spacer(minLength: 6)
                HUDModeBadge(mode: mode, appName: nil)
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minWidth: 270, maxWidth: 460)
        .background(HUDSurfaceBackground())
    }

    private func resultCard(record: VoiceRunRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: record.pasted ? "checkmark.circle.fill" : "doc.on.clipboard.fill")
                    .foregroundColor(.green)
                    .font(.system(size: 13))
                Text(record.pasted ? "Pasted" : "Copied")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.green)
                HUDModeBadge(mode: record.mode, appName: nil)
                Text(
                    String(
                        format: "STT %.1fs · LLM %.1fs",
                        Double(record.transcribeMs) / 1000.0,
                        Double(record.optimizeMs) / 1000.0
                    )
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.6))

                Spacer(minLength: 8)

                Button("Copy") {
                    coordinator.copyText(record.optimized, label: "Copied English")
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.cyan)

                Button {
                    coordinator.dismissHUD()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }

            Text(record.optimized)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Text("原文: \(record.transcript)")
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minWidth: 340, maxWidth: 490)
        .background(HUDSurfaceBackground())
    }

    private func errorCard(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                coordinator.dismissHUD()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minWidth: 280, maxWidth: 460)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.22, green: 0.08, blue: 0.08).opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.38), radius: 14, y: 6)
        )
    }
}

private struct RecordingPillView: View {
    @ObservedObject var coordinator: VoiceCoordinator
    let mode: OptimizationMode
    let appName: String?

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .shadow(color: Color.red.opacity(0.75), radius: 5)

            HStack(spacing: 3) {
                ForEach(Array(coordinator.waveformLevels.enumerated()), id: \.offset) { _, lvl in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white.opacity(0.92))
                        .frame(width: 3, height: CGFloat(6 + lvl * 20))
                        .animation(.linear(duration: 0.06), value: lvl)
                }
            }
            .frame(width: 93, height: 26)

            HUDModeBadge(mode: mode, appName: appName)

            Text(String(format: "%.1fs", coordinator.recordingElapsed))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .frame(width: 42, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fixedSize(horizontal: true, vertical: true)
        .background(HUDSurfaceBackground())
    }
}

private struct HUDModeBadge: View {
    let mode: OptimizationMode
    let appName: String?

    var body: some View {
        HStack(spacing: 4) {
            Text(mode.badgeLabel)
                .font(.system(size: 10.5, weight: .bold))
            if let appName, !appName.isEmpty {
                Text("· \(appName)")
                    .font(.system(size: 10.5))
                    .opacity(0.82)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 110, alignment: .leading)
            }
        }
        .foregroundColor(.cyan)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.cyan.opacity(0.16)))
    }
}

private struct HUDSurfaceBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.94))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.42), radius: 16, y: 8)
    }
}
