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
/// Implemented as a single unified focusable `UIViewRepresentable` pill (`canBecomeFocused = true`)
/// so there is no nested SwiftUI `Button` competing with Siri Remote pan/press focus.
///
/// 调节态（控件设置）由一个透明全屏捕获层接管遥控器输入：
/// 该层覆盖在根 `TabView` 之上，系统的侧栏胶囊此时不可达，因此连续上滑不会把焦点
/// 交给胶囊或唤出侧栏；上下滑 / 上下键调值，select 或返回退出调节态并回到胶囊按钮。
struct TVWheelAdjustButton<FocusID: Hashable>: View {
    let title: String?
    let valueText: String
    let canDecrement: Bool
    let canIncrement: Bool
    var tint: Color = .blue
    let focusBinding: FocusState<FocusID?>.Binding
    let focusID: FocusID
    let onStep: (Int) -> Void

    @State private var isEditing = false
    @State private var isCaptureCoverPresented = false
    /// 覆盖层完全关闭后恢复胶囊焦点；令牌变化用于强制重新请求一次焦点。
    @State private var pendingFocusRestore = false
    @State private var focusRequestToken: UUID?

    var body: some View {
        #if canImport(UIKit)
        TVWheelPillRepresentable(
            title: title,
            valueText: valueText,
            canDecrement: canDecrement,
            canIncrement: canIncrement,
            tint: UIColor(tint),
            isEditing: isEditing,
            isTargetFocus: focusBinding.wrappedValue == focusID,
            focusRequestToken: focusRequestToken,
            onEnterEditing: {
                guard !isEditing else { return }
                isEditing = true
                isCaptureCoverPresented = true
                TVWheelSoundPlayer.shared.playStepTick()
            },
            onExitEditing: {
                exitEditing()
            },
            onStep: { delta in
                step(delta)
            },
            onFocusChanged: { focused in
                // 只同步“聚焦到本控件”的情况；调节态由覆盖层退出，
                // 覆盖层出现时胶囊失焦不再自动退出编辑态。
                if focused {
                    if focusBinding.wrappedValue != focusID {
                        focusBinding.wrappedValue = focusID
                    }
                }
            }
        )
        .frame(height: 62)
        .fullScreenCover(isPresented: $isCaptureCoverPresented, onDismiss: {
            if pendingFocusRestore || isEditing {
                pendingFocusRestore = false
                finishEditing()
            }
        }) {
            TVWheelCaptureCover(
                onStep: { delta in
                    step(delta)
                },
                onExit: {
                    exitEditing()
                }
            )
            .presentationBackground(.clear)
        }
        .onDisappear {
            isEditing = false
            pendingFocusRestore = false
            isCaptureCoverPresented = false
        }
        #else
        Button {
            if canIncrement {
                onStep(1)
            } else if canDecrement {
                onStep(-1)
            }
        } label: {
            HStack(spacing: 8) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.callout.weight(.medium))
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.bold))
                Text(valueText)
                    .font(.callout.monospacedDigit().weight(.semibold))
            }
        }
        .buttonStyle(TVPillButtonStyle(isSelected: isEditing, tint: tint, minWidth: 176, minHeight: 62))
        .focusEffectDisabled()
        .focused(focusBinding, equals: focusID)
        #endif
    }

    private func step(_ delta: Int) {
        guard (delta > 0 && canIncrement) || (delta < 0 && canDecrement) else { return }
        onStep(delta)
        TVWheelSoundPlayer.shared.playStepTick()
    }

    private func exitEditing() {
        guard isEditing else { return }
        TVWheelSoundPlayer.shared.playStepTick()
        isEditing = false
        pendingFocusRestore = true
        isCaptureCoverPresented = false
    }

    private func finishEditing() {
        isEditing = false
        focusBinding.wrappedValue = focusID
        focusRequestToken = UUID()
    }
}

#if canImport(UIKit)
/// Accumulates a vertical pan gesture and emits at most one wheel step per gesture.
private struct WheelPanStepAccumulator {
    private var lastPanY: CGFloat = 0
    private var accumulatedDeltaY: CGFloat = 0
    private var didStepInCurrentPan = false
    private let stepThreshold: CGFloat = 28

    mutating func reset() {
        lastPanY = 0
        accumulatedDeltaY = 0
        didStepInCurrentPan = false
    }

    mutating func begin(at y: CGFloat) {
        lastPanY = y
        accumulatedDeltaY = 0
        didStepInCurrentPan = false
    }

    mutating func step(to y: CGFloat) -> Int? {
        let dy = y - lastPanY
        lastPanY = y
        accumulatedDeltaY += dy
        guard !didStepInCurrentPan else { return nil }
        if accumulatedDeltaY <= -stepThreshold {
            didStepInCurrentPan = true
            return 1
        }
        if accumulatedDeltaY >= stepThreshold {
            didStepInCurrentPan = true
            return -1
        }
        return nil
    }
}

private struct TVWheelPillRepresentable: UIViewRepresentable {
    let title: String?
    let valueText: String
    let canDecrement: Bool
    let canIncrement: Bool
    let tint: UIColor
    let isEditing: Bool
    let isTargetFocus: Bool
    let focusRequestToken: UUID?
    let onEnterEditing: () -> Void
    let onExitEditing: () -> Void
    let onStep: (Int) -> Void
    let onFocusChanged: (Bool) -> Void

    final class Coordinator {
        var wasTargetFocus = false
        var lastFocusRequestToken: UUID?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TVWheelPillUIView {
        let view = TVWheelPillUIView()
        applyState(to: view)
        return view
    }

    func updateUIView(_ uiView: TVWheelPillUIView, context: Context) {
        applyState(to: uiView)
        let focusRequested = context.coordinator.lastFocusRequestToken != focusRequestToken
        if isTargetFocus && (!context.coordinator.wasTargetFocus || focusRequested) && !uiView.isFocused {
            uiView.requestFocus()
        }
        context.coordinator.wasTargetFocus = isTargetFocus
        context.coordinator.lastFocusRequestToken = focusRequestToken
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TVWheelPillUIView, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let width = max(176, intrinsic.width)
        let height = intrinsic.height > 0 ? intrinsic.height : 62
        return CGSize(width: width, height: height)
    }

    private func applyState(to uiView: TVWheelPillUIView) {
        uiView.onEnterEditing = onEnterEditing
        uiView.onExitEditing = onExitEditing
        uiView.onStep = onStep
        uiView.onFocusChanged = onFocusChanged
        uiView.configure(
            title: title,
            valueText: valueText,
            canDecrement: canDecrement,
            canIncrement: canIncrement,
            tint: tint,
            isEditing: isEditing
        )
    }
}

@MainActor
private final class TVWheelPillUIView: UIView, UIGestureRecognizerDelegate {
    var onEnterEditing: (() -> Void)?
    var onExitEditing: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?

    private var isEditing = false
    private var canDecrement = true
    private var canIncrement = true
    private var tintColorValue: UIColor = .systemBlue

    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let topChevron = UIImageView()
    private let valueLabel = UILabel()
    private let bottomChevron = UIImageView()

    private var panStepAccumulator = WheelPanStepAccumulator()
    private var pendingSuppressedEndPressTypes: Set<UIPress.PressType> = []
    private var preferredMinWidth: CGFloat = 176

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { true }

    override var intrinsicContentSize: CGSize {
        let contentSize = contentStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: max(preferredMinWidth, ceil(contentSize.width) + 40), height: 62)
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerCurve = .continuous
        layer.masksToBounds = false

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        let calloutPointSize = UIFont.preferredFont(forTextStyle: .callout).pointSize
        let fourCharContentWidth = ("单页阅读" as NSString).size(
            withAttributes: [.font: UIFont.systemFont(ofSize: calloutPointSize, weight: .semibold)]
        ).width
        let fourCharPillWidth = max(176, ceil(fourCharContentWidth) + 44)
        preferredMinWidth = fourCharPillWidth

        titleLabel.font = .systemFont(ofSize: calloutPointSize, weight: .medium)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        topChevron.contentMode = .scaleAspectFit
        topChevron.setContentHuggingPriority(.required, for: .horizontal)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: calloutPointSize, weight: .semibold)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        bottomChevron.contentMode = .scaleAspectFit
        bottomChevron.setContentHuggingPriority(.required, for: .horizontal)

        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(topChevron)
        contentStack.addArrangedSubview(valueLabel)
        contentStack.addArrangedSubview(bottomChevron)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: fourCharPillWidth),
            heightAnchor.constraint(equalToConstant: 62),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            topChevron.widthAnchor.constraint(equalToConstant: 18),
            topChevron.heightAnchor.constraint(equalToConstant: 18),
            bottomChevron.widthAnchor.constraint(equalToConstant: 18),
            bottomChevron.heightAnchor.constraint(equalToConstant: 18)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.delegate = self
        addGestureRecognizer(pan)

        updateAppearance(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2.0
    }

    func configure(
        title: String?,
        valueText: String,
        canDecrement: Bool,
        canIncrement: Bool,
        tint: UIColor,
        isEditing: Bool
    ) {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        titleLabel.text = trimmedTitle
        titleLabel.isHidden = trimmedTitle.isEmpty
        valueLabel.text = valueText

        self.canDecrement = canDecrement
        self.canIncrement = canIncrement
        self.tintColorValue = tint
        self.isEditing = isEditing

        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)
        if isEditing {
            topChevron.image = UIImage(systemName: "chevron.up", withConfiguration: config)
            bottomChevron.image = UIImage(systemName: "chevron.down", withConfiguration: config)
            bottomChevron.isHidden = false
        } else {
            topChevron.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: config)
            bottomChevron.image = nil
            bottomChevron.isHidden = true
        }

        updateAppearance(animated: false)
        invalidateIntrinsicContentSize()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let nowFocused = isFocused
        coordinator.addCoordinatedAnimations({
            self.updateAppearance(animated: false)
        }, completion: nil)
        Task { @MainActor [weak self] in
            self?.onFocusChanged?(nowFocused)
        }
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            // 覆盖层关闭后焦点恢复可能晚一帧：再补一次请求，确保焦点回到胶囊。
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, self.window != nil, !self.isFocused else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    private func updateAppearance(animated: Bool) {
        let apply = {
            if self.isEditing {
                self.backgroundColor = self.tintColorValue
                self.layer.borderColor = UIColor.white.cgColor
                self.layer.borderWidth = 3
                self.transform = CGAffineTransform(scaleX: 1.07, y: 1.07)
                self.layer.shadowColor = self.tintColorValue.cgColor
                self.layer.shadowOpacity = 0.45
                self.layer.shadowRadius = 14
                self.layer.shadowOffset = CGSize(width: 0, height: 6)

                self.titleLabel.textColor = .white
                self.valueLabel.textColor = .white
                self.topChevron.tintColor = self.canIncrement ? .white : UIColor.white.withAlphaComponent(0.35)
                self.bottomChevron.tintColor = self.canDecrement ? .white : UIColor.white.withAlphaComponent(0.35)
            } else if self.isFocused {
                self.backgroundColor = .white
                self.layer.borderColor = UIColor.white.cgColor
                self.layer.borderWidth = 3
                self.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                self.layer.shadowColor = UIColor.white.cgColor
                self.layer.shadowOpacity = 0.22
                self.layer.shadowRadius = 12
                self.layer.shadowOffset = CGSize(width: 0, height: 6)

                self.titleLabel.textColor = .black
                self.valueLabel.textColor = .black
                self.topChevron.tintColor = UIColor.black.withAlphaComponent(0.7)
                self.bottomChevron.tintColor = UIColor.black.withAlphaComponent(0.7)
            } else {
                self.backgroundColor = UIColor.white.withAlphaComponent(0.12)
                self.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
                self.layer.borderWidth = 1
                self.transform = .identity
                self.layer.shadowOpacity = 0

                self.titleLabel.textColor = .white
                self.valueLabel.textColor = .white
                self.topChevron.tintColor = UIColor.white.withAlphaComponent(0.72)
                self.bottomChevron.tintColor = UIColor.white.withAlphaComponent(0.72)
            }
        }

        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Gesture & Remote Presses

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            return isEditing
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard isEditing else { return }
        switch recognizer.state {
        case .began:
            panStepAccumulator.begin(at: recognizer.translation(in: self).y)
        case .changed:
            if let step = panStepAccumulator.step(to: recognizer.translation(in: self).y) {
                onStep?(step)
            }
        default:
            panStepAccumulator.reset()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if isEditing {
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
                    pendingSuppressedEndPressTypes.insert(press.type)
                    onExitEditing?()
                    handled = true
                default:
                    break
                }
            } else if press.type == .select {
                pendingSuppressedEndPressTypes.insert(press.type)
                onEnterEditing?()
                handled = true
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if consumeSuppressedOrEditingPresses(presses) { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if consumeSuppressedOrEditingPresses(presses) { return }
        super.pressesCancelled(presses, with: event)
    }

    private func consumeSuppressedOrEditingPresses(_ presses: Set<UIPress>) -> Bool {
        var consumed = false
        for press in presses {
            if pendingSuppressedEndPressTypes.remove(press.type) != nil {
                consumed = true
            } else if isEditing {
                switch press.type {
                case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu:
                    consumed = true
                default:
                    break
                }
            } else if press.type == .select {
                consumed = true
            }
        }
        return consumed
    }
}

// MARK: - Full-screen Capture Cover for Wheel Editing

/// 透明全屏捕获层：只在滚轮处于调节态时通过 `fullScreenCover` 呈现。
/// 它盖住根 `TabView`（因此系统悬浮胶囊 / 侧栏不可达），内部唯一可聚焦的
/// `TVWheelCaptureUIView` 接收所有遥控器输入并转交给滚轮。
/// 说明：这是不可见的输入捕获层而非视觉模态，按 `docs/ui-redesign/HANDOFF.md`
/// 的例外约定使用 `.presentationBackground(.clear)`，不套 `.tvModalBackdrop()`。
private struct TVWheelCaptureCover: View {
    let onStep: (Int) -> Void
    let onExit: () -> Void

    var body: some View {
        TVWheelCaptureRepresentable(onStep: onStep, onExit: onExit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .onExitCommand(perform: onExit)
    }
}

private struct TVWheelCaptureRepresentable: UIViewRepresentable {
    let onStep: (Int) -> Void
    let onExit: () -> Void

    func makeUIView(context: Context) -> TVWheelCaptureUIView {
        let view = TVWheelCaptureUIView()
        view.onStep = onStep
        view.onExit = onExit
        return view
    }

    func updateUIView(_ uiView: TVWheelCaptureUIView, context: Context) {
        uiView.onStep = onStep
        uiView.onExit = onExit
    }
}

@MainActor
private final class TVWheelCaptureUIView: UIView, UIGestureRecognizerDelegate {
    var onStep: ((Int) -> Void)?
    var onExit: (() -> Void)?

    private var panStepAccumulator = WheelPanStepAccumulator()
    private var pendingSuppressedEndPressTypes: Set<UIPress.PressType> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool { true }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [self] }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        requestFocus()
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled, self.window != nil, !self.isFocused else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        // 捕获层是覆盖层中唯一可聚焦的项：拒绝焦点离开，直到 select / 返回退出。
        if context.previouslyFocusedItem === self, context.nextFocusedItem !== self {
            return false
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer { return true }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            panStepAccumulator.begin(at: recognizer.translation(in: self).y)
        case .changed:
            if let step = panStepAccumulator.step(to: recognizer.translation(in: self).y) {
                onStep?(step)
            }
        default:
            panStepAccumulator.reset()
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
                pendingSuppressedEndPressTypes.insert(press.type)
                onExit?()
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
        if consumeSuppressedOrEditingPresses(presses) { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if consumeSuppressedOrEditingPresses(presses) { return }
        super.pressesCancelled(presses, with: event)
    }

    private func consumeSuppressedOrEditingPresses(_ presses: Set<UIPress>) -> Bool {
        var consumed = false
        for press in presses {
            if pendingSuppressedEndPressTypes.remove(press.type) != nil {
                consumed = true
            } else {
                switch press.type {
                case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu:
                    consumed = true
                default:
                    break
                }
            }
        }
        return consumed
    }
}
#endif
