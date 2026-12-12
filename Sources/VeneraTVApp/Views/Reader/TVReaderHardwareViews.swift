import SwiftUI
import VeneraCore

#if canImport(UIKit)
import UIKit
#endif

#if canImport(GameController)
import GameController
#endif

// MARK: - Siri Remote Outer-Ring Jog Wheel Tracker

#if canImport(GameController)
/// Tracks circular clockwise/counter-clockwise touch traces on the Siri Remote
/// outer clickpad ring via `GCController.microGamepad` with `reportsAbsoluteDpadValues = true`.
/// Uses a shared owner-token coordinator so `Paged` <-> `Webtoon` view transitions never let
/// `dismantleUIView` on the outgoing view tear down the incoming view's registration, and always
/// re-arms `microGamepad` when unpaused after HUD navigation.
@MainActor
final class SiriRemoteJogWheelTracker: NSObject {
    static let shared = SiriRemoteJogWheelTracker()

    private var activeOwnerToken: UUID?
    private var isEnabled: Bool = true
    private var isPaused: Bool = false
    private var onJogStep: ((Int) -> Void)?
    private var onJogEnded: (() -> Void)?

    private var lastAngle: Double?
    private var accumulatedAngle: Double = 0
    private var lastSampleTimestamp: TimeInterval = 0
    private var hasNotifiedEnded: Bool = true
    private var isObservingControllers: Bool = false

    private let outerRingMinRadius: Double = 0.48
    private let releaseMaxRadius: Double = 0.16
    private let maxSingleSampleJumpRadians: Double = 1.25
    private let stepThresholdRadians: Double = 0.26
    private let sampleTimeoutSeconds: TimeInterval = 0.35

    private override init() {
        super.init()
    }

    func register(
        ownerToken: UUID,
        isEnabled: Bool,
        isPaused: Bool,
        onJogStep: @escaping @MainActor (Int) -> Void,
        onJogEnded: @escaping @MainActor () -> Void
    ) {
        activeOwnerToken = ownerToken
        self.isEnabled = isEnabled
        self.isPaused = isPaused
        self.onJogStep = onJogStep
        self.onJogEnded = onJogEnded
        resetGestureState(notifyEnded: false)
        startObservingControllersIfNeeded()
        syncControllerState()
    }

    func update(ownerToken: UUID, isEnabled: Bool, isPaused: Bool) {
        guard activeOwnerToken == ownerToken else { return }
        let wasActive = self.isEnabled && !self.isPaused
        self.isEnabled = isEnabled
        self.isPaused = isPaused
        let isActive = isEnabled && !isPaused

        if !isActive {
            if wasActive {
                resetGestureState(notifyEnded: true)
            }
            teardownControllers()
        } else if !wasActive {
            resetGestureState(notifyEnded: false)
            configureControllers()
        }
    }

    func unregister(ownerToken: UUID) {
        guard activeOwnerToken == ownerToken else { return }
        activeOwnerToken = nil
        onJogStep = nil
        onJogEnded = nil
        resetGestureState(notifyEnded: false)
        teardownControllers()
        stopObservingControllers()
    }

    func rearmControllersIfActive(ownerToken: UUID) {
        guard activeOwnerToken == ownerToken, isEnabled, !isPaused else { return }
        configureControllers()
    }

    private func startObservingControllersIfNeeded() {
        guard !isObservingControllers else { return }
        isObservingControllers = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleControllerListChanged),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleControllerListChanged),
            name: .GCControllerDidDisconnect,
            object: nil
        )
    }

    private func stopObservingControllers() {
        guard isObservingControllers else { return }
        NotificationCenter.default.removeObserver(self)
        isObservingControllers = false
    }

    @objc private func handleControllerListChanged() {
        syncControllerState()
    }

    private func syncControllerState() {
        if activeOwnerToken != nil && isEnabled && !isPaused {
            configureControllers()
        } else {
            teardownControllers()
        }
    }

    private func configureControllers() {
        guard activeOwnerToken != nil, isEnabled, !isPaused else { return }
        for controller in GCController.controllers() {
            guard let microGamepad = controller.microGamepad else { continue }
            microGamepad.reportsAbsoluteDpadValues = true
            microGamepad.dpad.valueChangedHandler = { [weak self] _, xValue, yValue in
                Task { @MainActor [weak self] in
                    self?.processSample(x: Double(xValue), y: Double(yValue))
                }
            }
        }
    }

    private func teardownControllers() {
        for controller in GCController.controllers() {
            guard let microGamepad = controller.microGamepad else { continue }
            microGamepad.dpad.valueChangedHandler = nil
            microGamepad.reportsAbsoluteDpadValues = false
        }
    }

    private func resetGestureState(notifyEnded: Bool = true) {
        lastAngle = nil
        accumulatedAngle = 0
        lastSampleTimestamp = 0
        if notifyEnded && !hasNotifiedEnded {
            hasNotifiedEnded = true
            onJogEnded?()
        } else if !notifyEnded {
            hasNotifiedEnded = true
        }
    }

    private func processSample(x: Double, y: Double) {
        guard activeOwnerToken != nil, isEnabled, !isPaused else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let radius = hypot(x, y)

        if radius < releaseMaxRadius {
            resetGestureState()
            return
        }

        guard radius >= outerRingMinRadius else {
            // Finger is moving near center (e.g. a linear swipe), do not treat as ring rotation.
            lastAngle = nil
            accumulatedAngle = 0
            return
        }

        let currentAngle = atan2(y, x)
        defer {
            lastAngle = currentAngle
            lastSampleTimestamp = now
        }

        guard let previousAngle = lastAngle,
              now - lastSampleTimestamp <= sampleTimeoutSeconds
        else {
            accumulatedAngle = 0
            return
        }

        var delta = currentAngle - previousAngle
        if delta > .pi {
            delta -= 2 * .pi
        } else if delta < -.pi {
            delta += 2 * .pi
        }

        guard abs(delta) <= maxSingleSampleJumpRadians else {
            accumulatedAngle = 0
            return
        }

        // Standard Cartesian coordinates (+x right, +y up): clockwise produces negative delta.
        accumulatedAngle += -delta

        var stepDelta = 0
        while accumulatedAngle >= stepThresholdRadians {
            accumulatedAngle -= stepThresholdRadians
            stepDelta += 1
        }
        while accumulatedAngle <= -stepThresholdRadians {
            accumulatedAngle += stepThresholdRadians
            stepDelta -= 1
        }

        if stepDelta != 0 {
            hasNotifiedEnded = false
            onJogStep?(stepDelta)
        }
    }
}
#endif

// MARK: - Shared Focus & Double-Select Helpers

#if canImport(UIKit)
@MainActor
private func requestReaderFocus(on view: UIView) {
    Task { @MainActor [weak view] in
        await Task.yield()
        guard let view, view.window != nil, view.canBecomeFocused else { return }
        UIFocusSystem.focusSystem(for: view)?.requestFocusUpdate(to: view)
        view.setNeedsFocusUpdate()
        view.updateFocusIfNeeded()

        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled, view.window != nil, view.canBecomeFocused, !view.isFocused else { return }
        UIFocusSystem.focusSystem(for: view)?.requestFocusUpdate(to: view)
        view.setNeedsFocusUpdate()
        view.updateFocusIfNeeded()
    }
}

@MainActor
private final class DoubleSelectDetector {
    private var pendingSingleTask: Task<Void, Never>?
    private var lastPressTimestamp: TimeInterval = 0
    private let doublePressInterval: TimeInterval = 0.28

    func handleSelectPress(
        isDoubleOnly: Bool,
        onSingle: @escaping @MainActor () -> Void,
        onDouble: @escaping @MainActor () -> Void
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        if pendingSingleTask != nil || (lastPressTimestamp > 0 && now - lastPressTimestamp <= doublePressInterval) {
            cancel()
            onDouble()
            return
        }
        lastPressTimestamp = now
        if isDoubleOnly {
            return
        }
        pendingSingleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self else { return }
            self.pendingSingleTask = nil
            self.lastPressTimestamp = 0
            onSingle()
        }
    }

    func cancel() {
        pendingSingleTask?.cancel()
        pendingSingleTask = nil
        lastPressTimestamp = 0
    }
}

// MARK: - Full-Screen Paged Reader Remote Overlay (Zero White Focus Overlay)

/// Invisible focusable UIKit responder covering the paged canvas so tvOS never paints a white focus halo,
/// while handling directional clicks, swipes (`ScrollDirectionMode`), double-select zoom + pan,
/// Play/Pause, and outer-ring jog wheel (with optional timeline preview scrubbing).
struct PagedReaderControlOverlay: UIViewRepresentable {
    let isPagedTurnRightToLeft: Bool
    let scrollDirection: ScrollDirectionMode
    let isJogWheelEnabled: Bool
    let isControlsLocked: Bool
    let isZoomed: Bool
    let isTimelinePreviewActive: Bool
    let onPreviousPage: () -> Void
    let onNextPage: () -> Void
    let onToggleOverlay: () -> Void
    let onToggleZoom: () -> Void
    let onZoomPanDelta: (CGSize) -> Void
    let onZoomStepPan: (CGSize) -> Void
    let onJogStep: (Int) -> Void
    let onJogEnded: () -> Void
    let onTimelinePreviewStep: (Int) -> Void
    let onConfirmTimelinePreview: () -> Void

    func makeUIView(context: Context) -> PagedReaderControlUIView {
        let view = PagedReaderControlUIView()
        updateState(of: view)
        return view
    }

    func updateUIView(_ uiView: PagedReaderControlUIView, context: Context) {
        updateState(of: uiView)
    }

    static func dismantleUIView(_ uiView: PagedReaderControlUIView, coordinator: ()) {
        uiView.teardown()
    }

    private func updateState(of view: PagedReaderControlUIView) {
        let wasLocked = view.isControlsLocked
        view.isPagedTurnRightToLeft = isPagedTurnRightToLeft
        view.scrollDirection = scrollDirection
        view.isJogWheelEnabled = isJogWheelEnabled
        view.isControlsLocked = isControlsLocked
        view.isZoomed = isZoomed
        view.isTimelinePreviewActive = isTimelinePreviewActive
        view.onPreviousPage = onPreviousPage
        view.onNextPage = onNextPage
        view.onToggleOverlay = onToggleOverlay
        view.onToggleZoom = onToggleZoom
        view.onZoomPanDelta = onZoomPanDelta
        view.onZoomStepPan = onZoomStepPan
        view.onJogStep = onJogStep
        view.onJogEnded = onJogEnded
        view.onTimelinePreviewStep = onTimelinePreviewStep
        view.onConfirmTimelinePreview = onConfirmTimelinePreview

        if wasLocked && !isControlsLocked {
            requestReaderFocus(on: view)
        }
    }
}

@MainActor
final class PagedReaderControlUIView: UIView {
    var isPagedTurnRightToLeft: Bool = false
    var scrollDirection: ScrollDirectionMode = .natural
    var isControlsLocked: Bool = false {
        didSet {
            panGestureRecognizer?.isEnabled = !isControlsLocked
            if isControlsLocked {
                selectDetector.cancel()
            }
            updateJogTrackerState()
        }
    }

    var isZoomed: Bool = false {
        didSet {
            if isZoomed != oldValue {
                selectDetector.cancel()
            }
            updateJogTrackerState()
        }
    }

    var isTimelinePreviewActive: Bool = false {
        didSet {
            if isTimelinePreviewActive {
                selectDetector.cancel()
            }
        }
    }

    var isJogWheelEnabled: Bool = true {
        didSet {
            updateJogTrackerState()
        }
    }

    var onPreviousPage: (() -> Void)?
    var onNextPage: (() -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onToggleZoom: (() -> Void)?
    var onZoomPanDelta: ((CGSize) -> Void)?
    var onZoomStepPan: ((CGSize) -> Void)?
    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?
    var onTimelinePreviewStep: ((Int) -> Void)?
    var onConfirmTimelinePreview: (() -> Void)?

    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var panTriggeredInCurrentTouch: Bool = false
    private var panStartPoint: CGPoint = .zero
    private var lastPanPoint: CGPoint = .zero
    private var previewPanAccumulator: CGFloat = 0
    private let selectDetector = DoubleSelectDetector()
    private let jogOwnerToken = UUID()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
        panGestureRecognizer = pan

        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.register(
            ownerToken: jogOwnerToken,
            isEnabled: isJogWheelEnabled,
            isPaused: isControlsLocked || isZoomed,
            onJogStep: { [weak self] delta in
                self?.onJogStep?(delta)
            },
            onJogEnded: { [weak self] in
                self?.onJogEnded?()
            }
        )
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool {
        !isControlsLocked
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && !isControlsLocked {
            requestReaderFocus(on: self)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === self {
            #if canImport(GameController)
            SiriRemoteJogWheelTracker.shared.rearmControllersIfActive(ownerToken: jogOwnerToken)
            #endif
        }
    }

    func teardown() {
        selectDetector.cancel()
        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.unregister(ownerToken: jogOwnerToken)
        #endif
    }

    private func updateJogTrackerState() {
        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.update(
            ownerToken: jogOwnerToken,
            isEnabled: isJogWheelEnabled,
            isPaused: isControlsLocked || isZoomed
        )
        #endif
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !isControlsLocked else {
            super.pressesBegan(presses, with: event)
            return
        }
        let handledTypes: Set<UIPress.PressType> = [
            .leftArrow, .rightArrow, .upArrow, .downArrow, .select, .playPause
        ]
        if presses.contains(where: { handledTypes.contains($0.type) }) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !isControlsLocked else {
            super.pressesEnded(presses, with: event)
            return
        }

        var didHandle = false
        for press in presses {
            if isTimelinePreviewActive {
                switch press.type {
                case .leftArrow:
                    didHandle = true
                    onTimelinePreviewStep?(isPagedTurnRightToLeft ? 1 : -1)
                case .rightArrow:
                    didHandle = true
                    onTimelinePreviewStep?(isPagedTurnRightToLeft ? -1 : 1)
                case .upArrow:
                    didHandle = true
                    onTimelinePreviewStep?(-1)
                case .downArrow:
                    didHandle = true
                    onTimelinePreviewStep?(1)
                case .select:
                    didHandle = true
                    onConfirmTimelinePreview?()
                case .playPause:
                    didHandle = true
                    onToggleOverlay?()
                default:
                    break
                }
                continue
            }

            if isZoomed {
                let panStep: CGFloat = 240
                switch press.type {
                case .leftArrow:
                    didHandle = true
                    onZoomStepPan?(CGSize(width: panStep, height: 0))
                case .rightArrow:
                    didHandle = true
                    onZoomStepPan?(CGSize(width: -panStep, height: 0))
                case .upArrow:
                    didHandle = true
                    onZoomStepPan?(CGSize(width: 0, height: panStep))
                case .downArrow:
                    didHandle = true
                    onZoomStepPan?(CGSize(width: 0, height: -panStep))
                case .select:
                    didHandle = true
                    selectDetector.handleSelectPress(
                        isDoubleOnly: true,
                        onSingle: {},
                        onDouble: { [weak self] in
                            self?.onToggleZoom?()
                        }
                    )
                case .playPause:
                    didHandle = true
                    onToggleOverlay?()
                default:
                    break
                }
                continue
            }

            switch press.type {
            case .leftArrow:
                didHandle = true
                if isPagedTurnRightToLeft {
                    onNextPage?()
                } else {
                    onPreviousPage?()
                }
            case .rightArrow:
                didHandle = true
                if isPagedTurnRightToLeft {
                    onPreviousPage?()
                } else {
                    onNextPage?()
                }
            case .upArrow:
                didHandle = true
                onPreviousPage?()
            case .downArrow:
                didHandle = true
                onNextPage?()
            case .select:
                didHandle = true
                selectDetector.handleSelectPress(
                    isDoubleOnly: false,
                    onSingle: { [weak self] in
                        self?.onNextPage?()
                    },
                    onDouble: { [weak self] in
                        self?.onToggleZoom?()
                    }
                )
            case .playPause:
                didHandle = true
                onToggleOverlay?()
            default:
                break
            }
        }

        if !didHandle {
            super.pressesEnded(presses, with: event)
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard !isControlsLocked else { return }

        if isTimelinePreviewActive {
            handlePreviewPan(recognizer)
            return
        }

        if isZoomed {
            handleZoomPan(recognizer)
            return
        }

        switch recognizer.state {
        case .began:
            panTriggeredInCurrentTouch = false
            panStartPoint = recognizer.translation(in: self)
        case .changed:
            guard !panTriggeredInCurrentTouch else { return }
            let translation = recognizer.translation(in: self)
            let dx = translation.x - panStartPoint.x
            let dy = translation.y - panStartPoint.y
            let threshold: CGFloat = 140

            if abs(dx) > abs(dy), abs(dx) >= threshold {
                panTriggeredInCurrentTouch = true
                // Natural horizontal swipe: swipe left (< 0) advances right in LTR;
                // traditional horizontal swipe: inverted.
                let advanceVisualRight = scrollDirection == .natural ? (dx < 0) : (dx > 0)
                if isPagedTurnRightToLeft {
                    if advanceVisualRight { onPreviousPage?() } else { onNextPage?() }
                } else {
                    if advanceVisualRight { onNextPage?() } else { onPreviousPage?() }
                }
            } else if abs(dy) >= threshold {
                panTriggeredInCurrentTouch = true
                let advanceForward = scrollDirection == .natural ? (dy < 0) : (dy > 0)
                if advanceForward { onNextPage?() } else { onPreviousPage?() }
            }
        default:
            panTriggeredInCurrentTouch = false
        }
    }

    private func handleZoomPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            lastPanPoint = recognizer.translation(in: self)
        case .changed:
            let current = recognizer.translation(in: self)
            let dx = current.x - lastPanPoint.x
            let dy = current.y - lastPanPoint.y
            lastPanPoint = current
            let sign: CGFloat = (scrollDirection == .natural) ? 1.0 : -1.0
            onZoomPanDelta?(CGSize(width: dx * sign * 1.45, height: dy * sign * 1.45))
        default:
            break
        }
    }

    private func handlePreviewPan(_ recognizer: UIPanGestureRecognizer) {
        let stepThreshold: CGFloat = 65
        switch recognizer.state {
        case .began:
            lastPanPoint = recognizer.translation(in: self)
            previewPanAccumulator = 0
        case .changed:
            let current = recognizer.translation(in: self)
            let dx = current.x - lastPanPoint.x
            lastPanPoint = current
            // Natural swipe left (< 0) advances visually right; traditional inverted.
            let visualStepSign: CGFloat = (scrollDirection == .natural) ? -1.0 : 1.0
            let modeSign: CGFloat = isPagedTurnRightToLeft ? -1.0 : 1.0
            previewPanAccumulator += dx * visualStepSign * modeSign
            var steps = 0
            while previewPanAccumulator >= stepThreshold {
                previewPanAccumulator -= stepThreshold
                steps += 1
            }
            while previewPanAccumulator <= -stepThreshold {
                previewPanAccumulator += stepThreshold
                steps -= 1
            }
            if steps != 0 {
                onTimelinePreviewStep?(steps)
            }
        default:
            previewPanAccumulator = 0
        }
    }
}

// MARK: - Continuous Webtoon UIScrollView Container

/// Hardware-backed continuous vertical Webtoon reader with configurable width percentage,
/// natural vs traditional touch scrolling, inertial momentum, double-select zoom/pan, and HUD focus isolation.
struct WebtoonScrollContainerView: UIViewRepresentable {
    let chapterId: String
    let pageCount: Int
    let pageStates: [Int: ReaderPageLoadState]
    let pageAspectRatios: [Int: Double]
    let widthRatio: Double
    let scrollDirection: ScrollDirectionMode
    let isJogWheelEnabled: Bool
    let isControlsLocked: Bool
    let isZoomed: Bool
    let zoomScale: CGFloat
    let isTimelinePreviewActive: Bool
    let jumpRequest: (pageIndex: Int, token: UUID)?
    let imageProvider: @MainActor (Int) async -> (image: UIImage, aspectRatio: Double)?
    let onVisiblePageChanged: (Int) -> Void
    let onPageAspectRatio: (Int, Double) -> Void
    let onToggleOverlay: () -> Void
    let onToggleZoom: () -> Void
    let onJogStep: (Int) -> Void
    let onJogEnded: () -> Void
    let onTimelinePreviewStep: (Int) -> Void
    let onConfirmTimelinePreview: () -> Void
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void

    func makeUIView(context: Context) -> WebtoonReaderContainerUIView {
        let view = WebtoonReaderContainerUIView()
        applyProperties(to: view)
        return view
    }

    func updateUIView(_ uiView: WebtoonReaderContainerUIView, context: Context) {
        applyProperties(to: uiView)
    }

    static func dismantleUIView(_ uiView: WebtoonReaderContainerUIView, coordinator: ()) {
        uiView.teardown()
    }

    private func applyProperties(to view: WebtoonReaderContainerUIView) {
        let wasLocked = view.isControlsLocked
        view.scrollDirection = scrollDirection
        view.isJogWheelEnabled = isJogWheelEnabled
        view.isControlsLocked = isControlsLocked
        view.isTimelinePreviewActive = isTimelinePreviewActive
        view.imageProvider = imageProvider
        view.onVisiblePageChanged = onVisiblePageChanged
        view.onPageAspectRatio = onPageAspectRatio
        view.onToggleOverlay = onToggleOverlay
        view.onToggleZoom = onToggleZoom
        view.onJogStep = onJogStep
        view.onJogEnded = onJogEnded
        view.onTimelinePreviewStep = onTimelinePreviewStep
        view.onConfirmTimelinePreview = onConfirmTimelinePreview
        view.onNextChapter = onNextChapter
        view.onPreviousChapter = onPreviousChapter

        view.setZoomState(isZoomed: isZoomed, targetScale: zoomScale)

        view.configure(
            chapterId: chapterId,
            pageCount: pageCount,
            pageStates: pageStates,
            pageAspectRatios: pageAspectRatios,
            widthRatio: widthRatio,
            jumpRequest: jumpRequest
        )

        if wasLocked && !isControlsLocked {
            requestReaderFocus(on: view)
        }
    }
}

@MainActor
final class WebtoonReaderContainerUIView: UIView, UIScrollViewDelegate {
    var scrollDirection: ScrollDirectionMode = .natural
    var isControlsLocked: Bool = false {
        didSet {
            panGestureRecognizer?.isEnabled = !isControlsLocked
            if isControlsLocked {
                stopMomentum()
                selectDetector.cancel()
            }
            updateJogTrackerState()
        }
    }

    var isTimelinePreviewActive: Bool = false {
        didSet {
            if isTimelinePreviewActive {
                stopMomentum()
                selectDetector.cancel()
            }
        }
    }

    var isJogWheelEnabled: Bool = true {
        didSet {
            updateJogTrackerState()
        }
    }

    var imageProvider: (@MainActor (Int) async -> (image: UIImage, aspectRatio: Double)?)?
    var onVisiblePageChanged: ((Int) -> Void)?
    var onPageAspectRatio: ((Int, Double) -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onToggleZoom: (() -> Void)?
    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?
    var onTimelinePreviewStep: ((Int) -> Void)?
    var onConfirmTimelinePreview: (() -> Void)?
    var onNextChapter: (() -> Void)?
    var onPreviousChapter: (() -> Void)?

    private let zoomContainerView = UIView()
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private var stackWidthConstraint: NSLayoutConstraint?

    private var currentChapterId: String = ""
    private var pageCount: Int = 0
    private var widthRatio: Double = 1.0
    private var slots: [WebtoonSlotView] = []
    private var slotHeightConstraints: [NSLayoutConstraint] = []
    private var knownAspectRatios: [Int: Double] = [:]
    private var measuredAspectRatioIndices: Set<Int> = []
    private var activeImageTasks: [Int: Task<Void, Never>] = [:]
    private var loadedImageIndices: Set<Int> = []
    private var lastJumpToken: UUID?
    private var pendingJumpRequest: (pageIndex: Int, token: UUID)?
    private var lastReportedPage: Int = 0

    // WP-09A: layout change versions. `widthVersion` follows the resolved
    // column width (widthRatio + bounds.width); `ratioVersion` follows the
    // per-page aspect ratios. `applied*` record what slotHeightConstraints
    // already reflect, so a no-op configure/layout does no whole-chapter work.
    private var appliedColumnWidth: CGFloat = 0
    private var widthVersion: Int = 0
    private var ratioVersion: Int = 0
    private var appliedWidthVersion: Int = -1
    private var appliedRatioVersion: Int = -1

    /// Data-free state signature so state changes can be detected without
    /// comparing potentially large `.loaded(Data)` payloads.
    private enum SlotStateSignature: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)

        init(_ state: ReaderPageLoadState) {
            switch state {
            case .idle: self = .idle
            case .loading: self = .loading
            case .loaded: self = .loaded
            case .failed(let message): self = .failed(message)
            }
        }
    }

    private var appliedSlotStates: [Int: SlotStateSignature] = [:]
    private var lastAppliedWindow: ReaderWindowPolicy.Window = .empty

    private var isZoomed: Bool = false
    private var currentZoomScale: CGFloat = 1.0
    private var panOffset: CGSize = .zero

    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var lastPanPoint: CGPoint = .zero
    private var previewPanAccumulator: CGFloat = 0
    private var velocityY: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private let selectDetector = DoubleSelectDetector()
    private let jogOwnerToken = UUID()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true

        zoomContainerView.translatesAutoresizingMaskIntoConstraints = false
        zoomContainerView.backgroundColor = .black
        addSubview(zoomContainerView)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.backgroundColor = .black
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        // Disable built-in UIKit scrollView pan so our unified pan gesture handles natural & traditional identically.
        scrollView.isScrollEnabled = false
        scrollView.delegate = self
        zoomContainerView.addSubview(scrollView)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.distribution = .fill
        stackView.spacing = 0
        scrollView.addSubview(stackView)

        let widthConstraint = stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, multiplier: 1.0)
        stackWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            zoomContainerView.topAnchor.constraint(equalTo: topAnchor),
            zoomContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            zoomContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            zoomContainerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: zoomContainerView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: zoomContainerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: zoomContainerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: zoomContainerView.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            widthConstraint
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
        panGestureRecognizer = pan

        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.register(
            ownerToken: jogOwnerToken,
            isEnabled: isJogWheelEnabled,
            isPaused: isControlsLocked || isZoomed,
            onJogStep: { [weak self] delta in
                self?.onJogStep?(delta)
            },
            onJogEnded: { [weak self] in
                self?.onJogEnded?()
            }
        )
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool {
        !isControlsLocked
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            setNeedsLayout()
            attemptPendingJumpIfReady()
            if !isControlsLocked {
                requestReaderFocus(on: self)
            }
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === self {
            #if canImport(GameController)
            SiriRemoteJogWheelTracker.shared.rearmControllersIfActive(ownerToken: jogOwnerToken)
            #endif
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Version-gated: a plain bounds change with the same resolved width no
        // longer walks every slot height constraint on the chapter.
        recalculateSlotHeightsIfNeeded()
        attemptPendingJumpIfReady()
    }

    func teardown() {
        stopMomentum()
        cancelAllImageTasks()
        selectDetector.cancel()
        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.unregister(ownerToken: jogOwnerToken)
        #endif
    }

    private func updateJogTrackerState() {
        #if canImport(GameController)
        SiriRemoteJogWheelTracker.shared.update(
            ownerToken: jogOwnerToken,
            isEnabled: isJogWheelEnabled,
            isPaused: isControlsLocked || isZoomed
        )
        #endif
    }

    func setZoomState(isZoomed: Bool, targetScale: CGFloat) {
        let clampedScale = isZoomed ? max(1.1, targetScale) : 1.0
        guard self.isZoomed != isZoomed || abs(self.currentZoomScale - clampedScale) > 0.01 else {
            return
        }
        self.isZoomed = isZoomed
        self.currentZoomScale = clampedScale
        selectDetector.cancel()
        stopMomentum()
        updateJogTrackerState()

        if !isZoomed {
            panOffset = .zero
        } else {
            panOffset = clampedPanOffset(panOffset)
        }
        applyZoomTransform(animated: true)
    }

    func configure(
        chapterId: String,
        pageCount: Int,
        pageStates: [Int: ReaderPageLoadState],
        pageAspectRatios: [Int: Double],
        widthRatio: Double,
        jumpRequest: (pageIndex: Int, token: UUID)?
    ) {
        if let jumpRequest, lastJumpToken != jumpRequest.token {
            pendingJumpRequest = jumpRequest
        }

        let widthRatioChanged = abs(self.widthRatio - widthRatio) > 0.001
        let chapterChanged = self.currentChapterId != chapterId || self.pageCount != pageCount

        self.widthRatio = WebtoonWidthPreset.clampedRatio(widthRatio)

        // Aspect ratios arrive a page at a time. Record only indices that
        // actually changed so a ratio-only update can touch those slots alone.
        var changedRatioIndices = Set<Int>()
        for (idx, ratio) in pageAspectRatios where ratio > 0 {
            if knownAspectRatios[idx] != ratio {
                knownAspectRatios[idx] = ratio
                changedRatioIndices.insert(idx)
            }
        }
        if !changedRatioIndices.isEmpty {
            ratioVersion += 1
        }

        if widthRatioChanged, let existingConstraint = stackWidthConstraint {
            existingConstraint.isActive = false
            let updated = stackView.widthAnchor.constraint(
                equalTo: scrollView.frameLayoutGuide.widthAnchor,
                multiplier: CGFloat(self.widthRatio)
            )
            updated.isActive = true
            stackWidthConstraint = updated
            layoutIfNeeded()
        }

        if chapterChanged {
            rebuildSlots(chapterId: chapterId, pageCount: pageCount, initialRatios: pageAspectRatios)
        } else {
            // A full recomputation is justified only by a column-width change.
            let didFullRecalc = recalculateSlotHeightsIfNeeded()
            if !didFullRecalc && !changedRatioIndices.isEmpty {
                // Ratio-only arrival: refresh just the affected slots.
                let indices = ReaderWindowPolicy.indicesNeedingHeightUpdate(
                    changedRatioIndices: changedRatioIndices,
                    count: slots.count
                )
                updateSlotHeights(for: indices)
                appliedRatioVersion = ratioVersion
            }
        }

        syncSlotStates(pageStates: pageStates)
        attemptPendingJumpIfReady()
    }

    private func attemptPendingJumpIfReady() {
        guard let pending = pendingJumpRequest else { return }
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        guard slots.indices.contains(pending.pageIndex) else {
            pendingJumpRequest = nil
            lastJumpToken = pending.token
            return
        }

        recalculateSlotHeightsIfNeeded()
        zoomContainerView.layoutIfNeeded()
        scrollView.layoutIfNeeded()

        guard scrollView.contentSize.height > 0 else { return }
        if pending.pageIndex > 0 && slots[pending.pageIndex].frame.minY <= 0 && scrollView.contentSize.height > scrollView.bounds.height {
            return
        }

        lastJumpToken = pending.token
        pendingJumpRequest = nil
        scrollToPage(index: pending.pageIndex, animated: false)
    }

    private func rebuildSlots(chapterId: String, pageCount: Int, initialRatios: [Int: Double]) {
        stopMomentum()
        cancelAllImageTasks()
        loadedImageIndices.removeAll()
        measuredAspectRatioIndices.removeAll()
        appliedSlotStates.removeAll()
        knownAspectRatios = initialRatios
        currentChapterId = chapterId
        self.pageCount = pageCount
        lastReportedPage = pendingJumpRequest?.pageIndex ?? 0

        for slot in slots {
            stackView.removeArrangedSubview(slot)
            slot.removeFromSuperview()
        }
        slots.removeAll()
        slotHeightConstraints.removeAll()

        // Every slot is recreated with the current width/ratios, so the current
        // versions are already reflected in the new constraints.
        syncColumnWidthVersion()
        appliedWidthVersion = widthVersion
        appliedRatioVersion = ratioVersion
        // Force the next syncSlotStates to reconcile images for this chapter
        // (or the pending jump target) rather than reusing the previous window.
        lastAppliedWindow = .empty

        let targetWidth = currentColumnWidth
        for index in 0..<pageCount {
            // 视图层换算：策略层只处理 0-based slot index，漫画逻辑页码为 index + 1。
            let slot = WebtoonSlotView(pageNumber: index + 1)
            let height = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: Double(targetWidth),
                aspectRatio: knownAspectRatios[index]
            ))
            let heightConstraint = slot.heightAnchor.constraint(equalToConstant: height)
            heightConstraint.isActive = true

            stackView.addArrangedSubview(slot)
            slots.append(slot)
            slotHeightConstraints.append(heightConstraint)
        }

        scrollView.setContentOffset(.zero, animated: false)
        if pendingJumpRequest == nil {
            updateVisibleWindowImages()
        }
    }

    private var currentColumnWidth: CGFloat {
        CGFloat(ReaderWindowPolicy.clampedColumnWidth(
            baseWidth: Double(bounds.width),
            widthRatio: widthRatio
        ))
    }

    /// Updates the width version when the resolved column width actually moves.
    private func syncColumnWidthVersion() {
        let width = currentColumnWidth
        if ReaderWindowPolicy.heightNeedsUpdate(current: Double(appliedColumnWidth), proposed: Double(width)) {
            appliedColumnWidth = width
            widthVersion += 1
        }
    }

    /// Recomputes every slot height only when the column-width version advanced.
    /// - returns: `true` when a full recomputation was actually performed.
    @discardableResult
    private func recalculateSlotHeightsIfNeeded() -> Bool {
        syncColumnWidthVersion()
        guard ReaderWindowPolicy.shouldRecalculateAllHeights(
            widthVersion: widthVersion,
            appliedWidthVersion: appliedWidthVersion
        ) else {
            return false
        }
        recalculateAllSlotHeights()
        appliedWidthVersion = widthVersion
        appliedRatioVersion = ratioVersion
        return true
    }

    /// Refreshes only the given 0-based slot indices (ratio-only arrivals).
    private func updateSlotHeights(for indices: [Int]) {
        guard !slots.isEmpty else { return }
        let targetWidth = currentColumnWidth
        for index in indices {
            guard slotHeightConstraints.indices.contains(index) else { continue }
            let proposed = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: Double(targetWidth),
                aspectRatio: knownAspectRatios[index]
            ))
            if ReaderWindowPolicy.heightNeedsUpdate(
                current: Double(slotHeightConstraints[index].constant),
                proposed: Double(proposed)
            ) {
                slotHeightConstraints[index].constant = proposed
            }
        }
    }

    private func recalculateAllSlotHeights() {
        guard !slots.isEmpty else { return }
        let targetWidth = currentColumnWidth
        for index in slots.indices {
            let proposed = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: Double(targetWidth),
                aspectRatio: knownAspectRatios[index]
            ))
            if ReaderWindowPolicy.heightNeedsUpdate(
                current: Double(slotHeightConstraints[index].constant),
                proposed: Double(proposed)
            ) {
                slotHeightConstraints[index].constant = proposed
            }
        }
    }

    private func syncSlotStates(pageStates: [Int: ReaderPageLoadState]) {
        guard !slots.isEmpty else { return }
        // Resolve the active range once. Slots far outside the retained window
        // are never walked; their state is reconciled when they scroll in.
        let active = ReaderWindowPolicy.imageRetentionRange(
            centerIndex: effectiveVisiblePageIndex,
            count: slots.count
        )
        guard active.isValid else { return }

        for index in active.lower...active.upper {
            let state = pageStates[index] ?? .idle
            let signature = SlotStateSignature(state)
            guard appliedSlotStates[index] != signature else { continue }
            appliedSlotStates[index] = signature

            switch state {
            case .loading, .idle:
                if slots[index].imageView.image == nil {
                    slots[index].showLoading()
                }
            case .failed(let message):
                slots[index].showError(message)
            case .loaded:
                if slots[index].imageView.image == nil, activeImageTasks[index] == nil {
                    loadImageIfVisibleOrNearby(index: index)
                }
            }
        }

        // The baseline refreshed the whole visible window on every call.
        // Reconcile only when the window actually moved.
        if active != lastAppliedWindow {
            updateVisibleWindowImages()
        }
    }

    /// 跳转 pending 时以跳转目标（0-based index）为中心，否则取滚动探测结果。
    /// ReaderViewModel 侧同样使用 0-based index；页码 +1 只在视图显示时换算。
    private var effectiveVisiblePageIndex: Int {
        if let pending = pendingJumpRequest {
            return ReaderWindowPolicy.visibleIndex(rawIndex: pending.pageIndex, count: slots.count)
        }
        return computeCurrentVisiblePageIndex()
    }

    private func updateVisibleWindowImages() {
        guard !slots.isEmpty else { return }
        let keep = ReaderWindowPolicy.imageRetentionRange(
            centerIndex: effectiveVisiblePageIndex,
            count: slots.count
        )
        guard keep.isValid else { return }
        lastAppliedWindow = keep

        // Snapshot before mutation; out-of-range indices are dropped defensively.
        for idx in Array(loadedImageIndices) where !keep.contains(idx) {
            if slots.indices.contains(idx) {
                slots[idx].clearImageForReuse()
            }
            loadedImageIndices.remove(idx)
            activeImageTasks[idx]?.cancel()
            activeImageTasks[idx] = nil
        }

        for idx in keep.lower...keep.upper {
            if slots[idx].imageView.image == nil && activeImageTasks[idx] == nil {
                loadImageIfVisibleOrNearby(index: idx)
            }
        }
    }

    private func loadImageIfVisibleOrNearby(index: Int) {
        guard index >= 0, index < slots.count else { return }
        guard let provider = imageProvider else { return }
        guard ReaderWindowPolicy.shouldPrefetch(
            index: index,
            centerIndex: effectiveVisiblePageIndex,
            count: slots.count
        ) else {
            return
        }

        let targetChapter = currentChapterId
        activeImageTasks[index]?.cancel()
        activeImageTasks[index] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await provider(index)
            self.activeImageTasks[index] = nil
            guard !Task.isCancelled, self.currentChapterId == targetChapter, index < self.slots.count else {
                return
            }
            guard let result else { return }

            self.slots[index].setLoadedImage(result.image)
            self.loadedImageIndices.insert(index)

            let ratio = result.aspectRatio
            // 比例逐页到达：判定通过后只更新该槽位，不做整章重算。
            let needsApply = ReaderWindowPolicy.shouldApplyMeasuredRatio(
                ratio: ratio,
                previousRatio: self.knownAspectRatios[index],
                alreadyMeasured: self.measuredAspectRatioIndices.contains(index)
            )
            if needsApply {
                self.measuredAspectRatioIndices.insert(index)
                let oldHeight = self.slotHeightConstraints[index].constant
                let newHeight = CGFloat(ReaderWindowPolicy.slotHeight(
                    columnWidth: Double(self.currentColumnWidth),
                    aspectRatio: ratio
                ))
                self.knownAspectRatios[index] = ratio
                self.slotHeightConstraints[index].constant = newHeight
                self.ratioVersion += 1
                self.appliedRatioVersion = self.ratioVersion
                self.onPageAspectRatio?(index, ratio)

                // Preserve reading position if a slot above the viewport changes height.
                let slotFrame = self.slots[index].frame
                if slotFrame.maxY < self.scrollView.contentOffset.y + 40 {
                    let delta = newHeight - oldHeight
                    let adjustedY = max(0, self.scrollView.contentOffset.y + delta)
                    self.scrollView.contentOffset.y = adjustedY
                }
            }
        }
    }

    private func scrollToPage(index: Int, animated: Bool) {
        guard index >= 0, index < slots.count else { return }
        zoomContainerView.layoutIfNeeded()
        scrollView.layoutIfNeeded()
        let targetY = min(max(0, slots[index].frame.minY), maxOffsetY)
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        lastReportedPage = index
        updateVisibleWindowImages()
    }

    private var maxOffsetY: CGFloat {
        max(0, scrollView.contentSize.height - scrollView.bounds.height)
    }

    private func applyScrollDelta(_ deltaY: CGFloat) {
        let clamped = min(max(0, scrollView.contentOffset.y + deltaY), maxOffsetY)
        scrollView.contentOffset = CGPoint(x: 0, y: clamped)
        handleScrollPositionChanged()
    }

    private func handleScrollPositionChanged() {
        updateVisibleWindowImages()
        let visible = computeCurrentVisiblePageIndex()
        if visible != lastReportedPage {
            lastReportedPage = visible
            onVisiblePageChanged?(visible)
        }
    }

    private func computeCurrentVisiblePageIndex() -> Int {
        guard !slots.isEmpty else { return 0 }
        let probeY = scrollView.contentOffset.y + scrollView.bounds.height * 0.3
        for (index, slot) in slots.enumerated() {
            if slot.frame.maxY >= probeY {
                return index
            }
        }
        return max(0, slots.count - 1)
    }

    // MARK: - Zoom & Pan Transform Helpers

    private func clampedPanOffset(_ proposed: CGSize) -> CGSize {
        guard isZoomed, bounds.width > 0, bounds.height > 0 else { return .zero }
        let maxPanX = max(0, (currentColumnWidth * currentZoomScale - bounds.width) / 2)
        let maxPanY = max(0, (bounds.height * currentZoomScale - bounds.height) / 2)
        return CGSize(
            width: min(maxPanX, max(-maxPanX, proposed.width)),
            height: min(maxPanY, max(-maxPanY, proposed.height))
        )
    }

    private func applyZoomPanDelta(dx: CGFloat, dy: CGFloat) {
        guard isZoomed else { return }
        let maxPanX = max(0, (currentColumnWidth * currentZoomScale - bounds.width) / 2)
        let maxPanY = max(0, (bounds.height * currentZoomScale - bounds.height) / 2)

        panOffset.width = min(maxPanX, max(-maxPanX, panOffset.width + dx))

        let proposedY = panOffset.height + dy
        let clampedY = min(maxPanY, max(-maxPanY, proposedY))
        let overflowY = proposedY - clampedY
        panOffset.height = clampedY
        applyZoomTransform(animated: false)

        if abs(overflowY) > 0.01 {
            applyScrollDelta(-overflowY / max(1.0, currentZoomScale))
        }
    }

    private func applyZoomTransform(animated: Bool) {
        let targetTransform: CGAffineTransform
        if isZoomed {
            targetTransform = CGAffineTransform(translationX: panOffset.width, y: panOffset.height)
                .scaledBy(x: currentZoomScale, y: currentZoomScale)
        } else {
            targetTransform = .identity
        }

        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                self.zoomContainerView.transform = targetTransform
            }
        } else {
            zoomContainerView.transform = targetTransform
        }
    }

    // MARK: - Smooth Touch Pan + Inertial Momentum

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard !isControlsLocked else { return }

        if isTimelinePreviewActive {
            handlePreviewPan(recognizer)
            return
        }

        if isZoomed {
            handleZoomPan(recognizer)
            return
        }

        // Natural: swipe up (negative translation) -> move viewport down (+offsetY).
        // Traditional: swipe down (positive translation) -> move viewport down (+offsetY).
        let directionSign: CGFloat = (scrollDirection == .natural) ? -1.0 : 1.0

        switch recognizer.state {
        case .began:
            stopMomentum()
            lastPanPoint = recognizer.translation(in: self)
        case .changed:
            let current = recognizer.translation(in: self)
            let delta = (current.y - lastPanPoint.y) * directionSign * 1.35
            lastPanPoint = current
            applyScrollDelta(delta)
        case .ended, .cancelled:
            let rawVelocityY = recognizer.velocity(in: self).y * directionSign * 1.15
            if abs(rawVelocityY) > 120 {
                startMomentum(initialVelocityY: rawVelocityY)
            }
        default:
            break
        }
    }

    private func handleZoomPan(_ recognizer: UIPanGestureRecognizer) {
        let sign: CGFloat = (scrollDirection == .natural) ? 1.0 : -1.0
        switch recognizer.state {
        case .began:
            stopMomentum()
            lastPanPoint = recognizer.translation(in: self)
        case .changed:
            let current = recognizer.translation(in: self)
            let dx = (current.x - lastPanPoint.x) * sign * 1.45
            let dy = (current.y - lastPanPoint.y) * sign * 1.45
            lastPanPoint = current
            applyZoomPanDelta(dx: dx, dy: dy)
        default:
            break
        }
    }

    private func handlePreviewPan(_ recognizer: UIPanGestureRecognizer) {
        let stepThreshold: CGFloat = 65
        let directionSign: CGFloat = (scrollDirection == .natural) ? -1.0 : 1.0
        switch recognizer.state {
        case .began:
            lastPanPoint = recognizer.translation(in: self)
            previewPanAccumulator = 0
        case .changed:
            let current = recognizer.translation(in: self)
            let dy = (current.y - lastPanPoint.y) * directionSign
            lastPanPoint = current
            previewPanAccumulator += dy
            var steps = 0
            while previewPanAccumulator >= stepThreshold {
                previewPanAccumulator -= stepThreshold
                steps += 1
            }
            while previewPanAccumulator <= -stepThreshold {
                previewPanAccumulator += stepThreshold
                steps -= 1
            }
            if steps != 0 {
                onTimelinePreviewStep?(steps)
            }
        default:
            previewPanAccumulator = 0
        }
    }

    private func startMomentum(initialVelocityY: CGFloat) {
        stopMomentum()
        velocityY = initialVelocityY
        lastDisplayTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(stepMomentum(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopMomentum() {
        displayLink?.invalidate()
        displayLink = nil
        velocityY = 0
    }

    @objc private func stepMomentum(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = CGFloat(min(0.05, max(0.001, now - lastDisplayTimestamp)))
        lastDisplayTimestamp = now

        let delta = velocityY * dt
        applyScrollDelta(delta)

        // Exponential damping tuned for 60Hz/120Hz tvOS displays.
        let damping = pow(0.92, dt * 60.0)
        velocityY *= damping

        if abs(velocityY) < 25 || scrollView.contentOffset.y <= 0 || scrollView.contentOffset.y >= maxOffsetY {
            stopMomentum()
        }
    }

    // MARK: - Remote Directional Clicks & Play/Pause

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !isControlsLocked else {
            super.pressesBegan(presses, with: event)
            return
        }
        let handledTypes: Set<UIPress.PressType> = [
            .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .playPause
        ]
        if presses.contains(where: { handledTypes.contains($0.type) }) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !isControlsLocked else {
            super.pressesEnded(presses, with: event)
            return
        }

        let stepDistance = max(320, bounds.height * 0.42)
        var didHandle = false

        for press in presses {
            if isTimelinePreviewActive {
                switch press.type {
                case .upArrow, .leftArrow:
                    didHandle = true
                    onTimelinePreviewStep?(-1)
                case .downArrow, .rightArrow:
                    didHandle = true
                    onTimelinePreviewStep?(1)
                case .select:
                    didHandle = true
                    onConfirmTimelinePreview?()
                case .playPause:
                    didHandle = true
                    onToggleOverlay?()
                default:
                    break
                }
                continue
            }

            if isZoomed {
                let panStep: CGFloat = 240
                switch press.type {
                case .leftArrow:
                    didHandle = true
                    applyZoomPanDelta(dx: panStep, dy: 0)
                case .rightArrow:
                    didHandle = true
                    applyZoomPanDelta(dx: -panStep, dy: 0)
                case .upArrow:
                    didHandle = true
                    applyZoomPanDelta(dx: 0, dy: panStep)
                case .downArrow:
                    didHandle = true
                    applyZoomPanDelta(dx: 0, dy: -panStep)
                case .select:
                    didHandle = true
                    selectDetector.handleSelectPress(
                        isDoubleOnly: true,
                        onSingle: {},
                        onDouble: { [weak self] in
                            self?.onToggleZoom?()
                        }
                    )
                case .playPause:
                    didHandle = true
                    onToggleOverlay?()
                default:
                    break
                }
                continue
            }

            switch press.type {
            case .upArrow:
                didHandle = true
                stopMomentum()
                if scrollView.contentOffset.y <= 4 {
                    onPreviousChapter?()
                } else {
                    let target = max(0, scrollView.contentOffset.y - stepDistance)
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                        self.scrollView.contentOffset.y = target
                    } completion: { _ in
                        self.handleScrollPositionChanged()
                    }
                }
            case .downArrow:
                didHandle = true
                stopMomentum()
                scrollStepDown(stepDistance: stepDistance)
            case .select:
                didHandle = true
                stopMomentum()
                selectDetector.handleSelectPress(
                    isDoubleOnly: false,
                    onSingle: { [weak self] in
                        self?.scrollStepDown(stepDistance: stepDistance)
                    },
                    onDouble: { [weak self] in
                        self?.onToggleZoom?()
                    }
                )
            case .leftArrow:
                didHandle = true
                onPreviousChapter?()
            case .rightArrow:
                didHandle = true
                onNextChapter?()
            case .playPause:
                didHandle = true
                stopMomentum()
                onToggleOverlay?()
            default:
                break
            }
        }

        if !didHandle {
            super.pressesEnded(presses, with: event)
        }
    }

    private func scrollStepDown(stepDistance: CGFloat) {
        if scrollView.contentOffset.y >= maxOffsetY - 4 {
            onNextChapter?()
        } else {
            let target = min(maxOffsetY, scrollView.contentOffset.y + stepDistance)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                self.scrollView.contentOffset.y = target
            } completion: { _ in
                self.handleScrollPositionChanged()
            }
        }
    }

    private func cancelAllImageTasks() {
        for task in activeImageTasks.values {
            task.cancel()
        }
        activeImageTasks.removeAll()
    }
}

@MainActor
private final class WebtoonSlotView: UIView {
    let imageView = UIImageView()
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private let pageNumber: Int

    init(pageNumber: Int) {
        self.pageNumber = pageNumber
        super.init(frame: .zero)
        backgroundColor = .black

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        addSubview(imageView)

        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.hidesWhenStopped = true
        indicator.color = .white
        addSubview(indicator)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        statusLabel.text = "第 \(pageNumber) 页"
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -14),

            statusLabel.topAnchor.constraint(equalTo: indicator.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showLoading() {
        statusLabel.text = "第 \(pageNumber) 页"
        statusLabel.isHidden = false
        indicator.startAnimating()
    }

    func showError(_ message: String) {
        indicator.stopAnimating()
        statusLabel.text = message
        statusLabel.isHidden = false
    }

    func setLoadedImage(_ image: UIImage) {
        imageView.image = image
        indicator.stopAnimating()
        statusLabel.isHidden = true
    }

    func clearImageForReuse() {
        imageView.image = nil
        statusLabel.text = "第 \(pageNumber) 页"
        statusLabel.isHidden = false
    }
}
#endif
