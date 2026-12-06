import Foundation
import SwiftUI

#if canImport(AudioToolbox)
import AudioToolbox
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Synthesizes a subtle mechanical picker-wheel click WAV in memory and plays it with low latency on tvOS.
@MainActor
final class TVWheelSoundPlayer {
    static let shared = TVWheelSoundPlayer()

    #if canImport(AudioToolbox)
    private var soundID: SystemSoundID = 0
    private var isPrepared = false
    #endif

    private init() {}

    func playStepTick() {
        #if canImport(AudioToolbox)
        prepareIfNeeded()
        if soundID != 0 {
            AudioServicesPlaySystemSound(soundID)
        }
        #endif
    }

    #if canImport(AudioToolbox)
    private func prepareIfNeeded() {
        guard !isPrepared else { return }
        isPrepared = true

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera_tv_wheel_tick_v1.wav")
        if !FileManager.default.fileExists(atPath: tempURL.path) {
            let wavData = Self.makeMechanicalTickWAVData()
            try? wavData.write(to: tempURL, options: .atomic)
        }

        var loadedID: SystemSoundID = 0
        let status = AudioServicesCreateSystemSoundID(tempURL as CFURL, &loadedID)
        if status == kAudioServicesNoError {
            soundID = loadedID
        }
    }

    /// Generates an 18 ms 44.1 kHz 16-bit mono PCM WAV click with fast exponential decay.
    private static func makeMechanicalTickWAVData() -> Data {
        let sampleRate = 44_100
        let sampleCount = (sampleRate * 18) / 1000 // ~793 samples
        let dataByteCount = sampleCount * 2

        var data = Data(capacity: 44 + dataByteCount)

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }

        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }

        // RIFF / WAVE header
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendUInt32(UInt32(36 + dataByteCount))
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendUInt32(16)                                  // PCM subchunk size
        appendUInt16(1)                                   // Linear PCM
        appendUInt16(1)                                   // Mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))              // Byte rate
        appendUInt16(2)                                   // Block align
        appendUInt16(16)                                  // Bits per sample
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendUInt32(UInt32(dataByteCount))

        for index in 0..<sampleCount {
            let t = Double(index) / Double(sampleRate)
            let progress = Double(index) / Double(sampleCount)
            let envelope = exp(-progress * 9.5) * (index < 12 ? Double(index) / 12.0 : 1.0)
            let freq = 1350.0 - 750.0 * progress
            let sample = sin(2.0 * .pi * freq * t) * envelope * 0.42
            let clamped = max(-1.0, min(1.0, sample))
            var int16Sample = Int16(clamped * Double(Int16.max)).littleEndian
            data.append(Data(bytes: &int16Sample, count: 2))
        }

        return data
    }
    #endif
}

/// Interactive tvOS click-to-enter, swipe-up/down-to-adjust numeric wheel pill button.
/// Press Select to enter lock-scroll adjustment mode; swipe up/down (or D-pad up/down) to step with
/// mechanical tick sound; press Menu (Back) or Select again to exit and return focus to the button.
struct TVWheelAdjustButton<FocusID: Hashable>: View {
    let title: String?
    let valueText: String
    let canDecrement: Bool
    let canIncrement: Bool
    var tint: Color = .teal
    let focusBinding: FocusState<FocusID?>.Binding
    let focusID: FocusID
    let onStep: (Int) -> Void

    @State private var isEditing = false

    var body: some View {
        Button {
            if !isEditing {
                isEditing = true
                TVWheelSoundPlayer.shared.playStepTick()
            }
        } label: {
            HStack(spacing: 12) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.callout.weight(.medium))
                }

                HStack(spacing: 8) {
                    Image(systemName: isEditing ? "chevron.up" : "chevron.up.chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isEditing ? (canIncrement ? Color.white : Color.white.opacity(0.35)) : Color.secondary)

                    Text(valueText)
                        .font(.headline.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)

                    if isEditing {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(canDecrement ? Color.white : Color.white.opacity(0.35))
                    }
                }
                .padding(.horizontal, isEditing ? 12 : 4)
                .padding(.vertical, isEditing ? 4 : 0)
                .background(
                    isEditing ? tint.opacity(0.36) : Color.clear,
                    in: Capsule()
                )

                if isEditing {
                    Text("上下滑动调节 · 确定/返回完成")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(TVPillButtonStyle(isSelected: isEditing, tint: tint))
        .focused(focusBinding, equals: focusID)
        .overlay {
            #if canImport(UIKit)
            if isEditing {
                TVWheelCaptureOverlay(
                    onStep: { delta in
                        guard (delta > 0 && canIncrement) || (delta < 0 && canDecrement) else { return }
                        onStep(delta)
                        TVWheelSoundPlayer.shared.playStepTick()
                    },
                    onExitEditing: {
                        TVWheelSoundPlayer.shared.playStepTick()
                        isEditing = false
                        focusBinding.wrappedValue = focusID
                        Task { @MainActor in
                            await Task.yield()
                            focusBinding.wrappedValue = focusID
                        }
                    }
                )
            }
            #endif
        }
        .onChange(of: focusBinding.wrappedValue) { _, newFocus in
            if isEditing && newFocus != nil && newFocus != focusID {
                isEditing = false
            }
        }
        .onDisappear {
            isEditing = false
        }
    }
}

#if canImport(UIKit)
private struct TVWheelCaptureOverlay: UIViewRepresentable {
    let onStep: (Int) -> Void
    let onExitEditing: () -> Void

    func makeUIView(context: Context) -> TVWheelCaptureUIView {
        let view = TVWheelCaptureUIView()
        view.onStep = onStep
        view.onExitEditing = onExitEditing
        return view
    }

    func updateUIView(_ uiView: TVWheelCaptureUIView, context: Context) {
        uiView.onStep = onStep
        uiView.onExitEditing = onExitEditing
        uiView.claimFocusIfNeeded()
    }
}

@MainActor
private final class TVWheelCaptureUIView: UIView {
    var onStep: ((Int) -> Void)?
    var onExitEditing: (() -> Void)?

    private var lastPanY: CGFloat = 0
    private var accumulatedDeltaY: CGFloat = 0
    private let stepThreshold: CGFloat = 28

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        claimFocusIfNeeded()
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        // Lock focus inside the wheel control until Select or Menu exits editing mode.
        if context.previouslyFocusedItem === self, context.nextFocusedItem !== self {
            return false
        }
        return true
    }

    func claimFocusIfNeeded() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            lastPanY = point.y
            accumulatedDeltaY = 0
        case .changed:
            let dy = point.y - lastPanY
            lastPanY = point.y
            accumulatedDeltaY += dy

            while accumulatedDeltaY <= -stepThreshold {
                accumulatedDeltaY += stepThreshold
                onStep?(1)
            }
            while accumulatedDeltaY >= stepThreshold {
                accumulatedDeltaY -= stepThreshold
                onStep?(-1)
            }
        default:
            lastPanY = 0
            accumulatedDeltaY = 0
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            switch press.type {
            case .upArrow:
                onStep?(1)
                handled = true
            case .downArrow:
                onStep?(-1)
                handled = true
            case .leftArrow, .rightArrow:
                handled = true
            case .select, .menu:
                onExitEditing?()
                handled = true
            default:
                break
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let shouldConsume = presses.contains {
            switch $0.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu:
                return true
            default:
                return false
            }
        }
        if !shouldConsume {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let shouldConsume = presses.contains {
            switch $0.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu:
                return true
            default:
                return false
            }
        }
        if !shouldConsume {
            super.pressesCancelled(presses, with: event)
        }
    }
}
#endif
