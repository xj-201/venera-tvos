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
/// Press Select to enter editing mode; swipe up/down or press Up/Down arrows to step with
/// mechanical tick sound; press Menu (Back) or Select again to exit and stay focused on the pill.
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
            onEnterEditing: {
                guard !isEditing else { return }
                isEditing = true
                TVWheelSoundPlayer.shared.playStepTick()
            },
            onExitEditing: {
                guard isEditing else { return }
                isEditing = false
                TVWheelSoundPlayer.shared.playStepTick()
                focusBinding.wrappedValue = focusID
            },
            onStep: { delta in
                guard (delta > 0 && canIncrement) || (delta < 0 && canDecrement) else { return }
                onStep(delta)
                TVWheelSoundPlayer.shared.playStepTick()
            },
            onFocusChanged: { focused in
                if focused {
                    if focusBinding.wrappedValue != focusID {
                        focusBinding.wrappedValue = focusID
                    }
                } else if isEditing {
                    isEditing = false
                }
            }
        )
        .frame(height: 62)
        .onChange(of: focusBinding.wrappedValue) { _, newFocus in
            if isEditing && newFocus != nil && newFocus != focusID {
                isEditing = false
            }
        }
        .onDisappear {
            isEditing = false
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
}

#if canImport(UIKit)
private struct TVWheelPillRepresentable: UIViewRepresentable {
    let title: String?
    let valueText: String
    let canDecrement: Bool
    let canIncrement: Bool
    let tint: UIColor
    let isEditing: Bool
    let isTargetFocus: Bool
    let onEnterEditing: () -> Void
    let onExitEditing: () -> Void
    let onStep: (Int) -> Void
    let onFocusChanged: (Bool) -> Void

    final class Coordinator {
        var wasTargetFocus = false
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
        if isTargetFocus && !context.coordinator.wasTargetFocus && !uiView.isFocused {
            uiView.requestFocus()
        }
        context.coordinator.wasTargetFocus = isTargetFocus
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

    private var lastPanY: CGFloat = 0
    private var accumulatedDeltaY: CGFloat = 0
    private let stepThreshold: CGFloat = 28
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

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if isEditing, context.previouslyFocusedItem === self, context.nextFocusedItem !== self {
            return false
        }
        return true
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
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
#endif

#if canImport(UIKit)
/// Focusable tvOS discrete node slider track: a horizontal line with selectable nodes.
/// Focus it and swipe left/right or press Left/Right arrows to move between nodes.
struct TVNodeSliderTrack<FocusID: Hashable>: View {
    let nodeCount: Int
    let selectedIndex: Int
    var tint: Color = .blue
    let focusBinding: FocusState<FocusID?>.Binding
    let focusID: FocusID
    let onSelectIndex: (Int) -> Void

    var body: some View {
        TVNodeSliderTrackRepresentable(
            nodeCount: nodeCount,
            selectedIndex: selectedIndex,
            tint: UIColor(tint),
            isTargetFocus: focusBinding.wrappedValue == focusID,
            onSelectIndex: { idx in
                onSelectIndex(idx)
                TVWheelSoundPlayer.shared.playStepTick()
            },
            onFocusChanged: { focused in
                if focused, focusBinding.wrappedValue != focusID {
                    focusBinding.wrappedValue = focusID
                }
            }
        )
    }
}

private struct TVNodeSliderTrackRepresentable<FocusID: Hashable>: UIViewRepresentable {
    let nodeCount: Int
    let selectedIndex: Int
    let tint: UIColor
    let isTargetFocus: Bool
    let onSelectIndex: (Int) -> Void
    let onFocusChanged: (Bool) -> Void

    final class Coordinator {
        var wasTargetFocus = false
        var lastSelectedIndex: Int?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TVNodeSliderUIView {
        let view = TVNodeSliderUIView()
        context.coordinator.lastSelectedIndex = selectedIndex
        apply(to: view, forceSelectedIndex: true)
        return view
    }

    func updateUIView(_ uiView: TVNodeSliderUIView, context: Context) {
        let selectedIndexChanged = context.coordinator.lastSelectedIndex != selectedIndex
        context.coordinator.lastSelectedIndex = selectedIndex
        apply(to: uiView, forceSelectedIndex: selectedIndexChanged)
        if isTargetFocus && !context.coordinator.wasTargetFocus && !uiView.isFocused {
            uiView.requestFocus()
        }
        context.coordinator.wasTargetFocus = isTargetFocus
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TVNodeSliderUIView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 600, height: 44)
    }

    private func apply(to uiView: TVNodeSliderUIView, forceSelectedIndex: Bool) {
        uiView.onSelectIndex = onSelectIndex
        uiView.onFocusChanged = onFocusChanged
        uiView.configure(
            nodeCount: nodeCount,
            selectedIndex: selectedIndex,
            tint: tint,
            forceSelectedIndex: forceSelectedIndex
        )
    }
}

@MainActor
private final class TVNodeSliderUIView: UIView, UIGestureRecognizerDelegate {
    var onSelectIndex: ((Int) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?

    private var nodeCount = 2
    private var selectedIndex = 0
    private var tintColorValue: UIColor = .systemBlue

    private var lastPanX: CGFloat = 0
    private var accumulatedDeltaX: CGFloat = 0
    private let stepThreshold: CGFloat = 36
    private let horizontalInset: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        layer.cornerCurve = .continuous
        contentMode = .redraw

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

    func configure(nodeCount: Int, selectedIndex: Int, tint: UIColor, forceSelectedIndex: Bool) {
        self.nodeCount = max(2, nodeCount)
        if forceSelectedIndex {
            self.selectedIndex = min(max(selectedIndex, 0), self.nodeCount - 1)
        } else {
            self.selectedIndex = min(max(self.selectedIndex, 0), self.nodeCount - 1)
        }
        self.tintColorValue = tint
        updateChrome()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height / 2, 22)
        setNeedsDisplay()
    }

    private func nodeX(at index: Int) -> CGFloat {
        let usable = max(1, bounds.width - horizontalInset * 2)
        let ratio = CGFloat(index) / CGFloat(max(1, nodeCount - 1))
        return horizontalInset + usable * ratio
    }

    override func draw(_ rect: CGRect) {
        let midY = bounds.midY
        let lineHeight: CGFloat = 6
        let startX = nodeX(at: 0)
        let endX = nodeX(at: nodeCount - 1)
        let selectedX = nodeX(at: selectedIndex)

        let baseRect = CGRect(x: startX, y: midY - lineHeight / 2, width: max(0, endX - startX), height: lineHeight)
        let basePath = UIBezierPath(roundedRect: baseRect, cornerRadius: lineHeight / 2)
        UIColor.white.withAlphaComponent(0.22).setFill()
        basePath.fill()

        if selectedX > startX {
            let activeRect = CGRect(x: startX, y: midY - lineHeight / 2, width: selectedX - startX, height: lineHeight)
            let activePath = UIBezierPath(roundedRect: activeRect, cornerRadius: lineHeight / 2)
            tintColorValue.setFill()
            activePath.fill()
        }

        for idx in 0..<nodeCount {
            let isSelected = idx == selectedIndex
            let radius: CGFloat = isSelected ? 8 : 5
            let x = nodeX(at: idx)
            let circle = UIBezierPath(ovalIn: CGRect(x: x - radius, y: midY - radius, width: radius * 2, height: radius * 2))
            if isSelected {
                tintColorValue.setFill()
            } else {
                (isFocused ? UIColor.white : UIColor.white.withAlphaComponent(0.75)).setFill()
            }
            circle.fill()
            if isSelected {
                UIColor.white.setStroke()
                circle.lineWidth = 2
                circle.stroke()
            }
        }
    }

    private func updateChrome() {
        layer.borderWidth = isFocused ? 3 : 1
        layer.borderColor = (isFocused ? UIColor.white : UIColor.white.withAlphaComponent(0.16)).cgColor
        backgroundColor = isFocused ? UIColor.white.withAlphaComponent(0.16) : UIColor.white.withAlphaComponent(0.08)
        transform = isFocused ? CGAffineTransform(scaleX: 1.03, y: 1.03) : .identity
        layer.shadowColor = UIColor.white.cgColor
        layer.shadowOpacity = isFocused ? 0.2 : 0
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        setNeedsDisplay()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let nowFocused = isFocused
        coordinator.addCoordinatedAnimations({ self.updateChrome() }, completion: nil)
        Task { @MainActor [weak self] in
            self?.onFocusChanged?(nowFocused)
        }
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if context.previouslyFocusedItem === self,
           context.focusHeading == .left || context.focusHeading == .right {
            return false
        }
        return true
    }

    func requestFocus() {
        guard window != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.window != nil else { return }
            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: self)
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    private func step(by delta: Int) {
        let newIndex = min(max(selectedIndex + delta, 0), nodeCount - 1)
        guard newIndex != selectedIndex else { return }
        selectedIndex = newIndex
        setNeedsDisplay()
        onSelectIndex?(newIndex)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            return isFocused
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard isFocused else { return }
        let point = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            lastPanX = point.x
            accumulatedDeltaX = 0
        case .changed:
            let dx = point.x - lastPanX
            lastPanX = point.x
            accumulatedDeltaX += dx
            while accumulatedDeltaX >= stepThreshold {
                accumulatedDeltaX -= stepThreshold
                step(by: 1)
            }
            while accumulatedDeltaX <= -stepThreshold {
                accumulatedDeltaX += stepThreshold
                step(by: -1)
            }
        default:
            lastPanX = 0
            accumulatedDeltaX = 0
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            switch press.type {
            case .leftArrow:
                step(by: -1)
                handled = true
            case .rightArrow:
                step(by: 1)
                handled = true
            default:
                break
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }
}
#endif
