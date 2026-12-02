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
@MainActor
final class SiriRemoteJogWheelTracker: NSObject {
    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled {
                configureControllers()
            } else {
                resetGestureState()
                teardownControllers()
            }
        }
    }

    var isPaused: Bool = false {
        didSet {
            if isPaused {
                resetGestureState()
            }
        }
    }

    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?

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

    func start() {
        if !isObservingControllers {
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
        configureControllers()
    }

    func stop() {
        if isObservingControllers {
            NotificationCenter.default.removeObserver(self)
            isObservingControllers = false
        }
        teardownControllers()
        resetGestureState()
    }

    @objc private func handleControllerListChanged() {
        configureControllers()
    }

    private func configureControllers() {
        guard isEnabled else { return }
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

    private func resetGestureState() {
        lastAngle = nil
        accumulatedAngle = 0
        lastSampleTimestamp = 0
        if !hasNotifiedEnded {
            hasNotifiedEnded = true
            onJogEnded?()
        }
    }

    private func processSample(x: Double, y: Double) {
        guard isEnabled, !isPaused else { return }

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

// MARK: - Full-Screen Paged Reader Remote Overlay (Zero White Focus Overlay)

#if canImport(UIKit)
/// Invisible focusable UIKit responder covering the paged canvas so tvOS never paints a white focus halo,
/// while handling directional clicks, swipes (`ScrollDirectionMode`), Play/Pause, and outer-ring jog wheel.
struct PagedReaderControlOverlay: UIViewRepresentable {
    let readingMode: ReadingMode
    let scrollDirection: ScrollDirectionMode
    let isJogWheelEnabled: Bool
    let isControlsLocked: Bool
    let onPreviousPage: () -> Void
    let onNextPage: () -> Void
    let onToggleOverlay: () -> Void
    let onJogStep: (Int) -> Void
    let onJogEnded: () -> Void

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
        view.readingMode = readingMode
        view.scrollDirection = scrollDirection
        view.isJogWheelEnabled = isJogWheelEnabled
        view.isControlsLocked = isControlsLocked
        view.onPreviousPage = onPreviousPage
        view.onNextPage = onNextPage
        view.onToggleOverlay = onToggleOverlay
        view.onJogStep = onJogStep
        view.onJogEnded = onJogEnded

        if wasLocked && !isControlsLocked {
            DispatchQueue.main.async {
                view.setNeedsFocusUpdate()
                view.updateFocusIfNeeded()
            }
        }
    }
}

@MainActor
final class PagedReaderControlUIView: UIView {
    var readingMode: ReadingMode = .leftToRight
    var scrollDirection: ScrollDirectionMode = .natural
    var isControlsLocked: Bool = false {
        didSet {
            panGestureRecognizer?.isEnabled = !isControlsLocked
            #if canImport(GameController)
            jogTracker.isPaused = isControlsLocked
            #endif
        }
    }

    var isJogWheelEnabled: Bool = true {
        didSet {
            #if canImport(GameController)
            jogTracker.isEnabled = isJogWheelEnabled
            #endif
        }
    }

    var onPreviousPage: (() -> Void)?
    var onNextPage: (() -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?

    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var panTriggeredInCurrentTouch: Bool = false
    private var panStartPoint: CGPoint = .zero

    #if canImport(GameController)
    private lazy var jogTracker = SiriRemoteJogWheelTracker()
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
        panGestureRecognizer = pan

        #if canImport(GameController)
        jogTracker.onJogStep = { [weak self] delta in
            self?.onJogStep?(delta)
        }
        jogTracker.onJogEnded = { [weak self] in
            self?.onJogEnded?()
        }
        jogTracker.start()
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool {
        !isControlsLocked
    }

    func teardown() {
        #if canImport(GameController)
        jogTracker.stop()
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
            switch press.type {
            case .leftArrow:
                didHandle = true
                if readingMode.isRightToLeft {
                    onNextPage?()
                } else {
                    onPreviousPage?()
                }
            case .rightArrow:
                didHandle = true
                if readingMode.isRightToLeft {
                    onPreviousPage?()
                } else {
                    onNextPage?()
                }
            case .upArrow:
                didHandle = true
                onPreviousPage?()
            case .downArrow, .select:
                didHandle = true
                onNextPage?()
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
                if readingMode.isRightToLeft {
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
}

// MARK: - Continuous Webtoon UIScrollView Container

/// Hardware-backed continuous vertical Webtoon reader with configurable width percentage,
/// natural vs traditional touch scrolling, inertial momentum, and HUD focus isolation.
struct WebtoonScrollContainerView: UIViewRepresentable {
    let chapterId: String
    let pageCount: Int
    let pageStates: [Int: ReaderPageLoadState]
    let pageAspectRatios: [Int: Double]
    let widthRatio: Double
    let scrollDirection: ScrollDirectionMode
    let isJogWheelEnabled: Bool
    let isControlsLocked: Bool
    let jumpRequest: (pageIndex: Int, token: UUID)?
    let imageProvider: @MainActor (Int) async -> (image: UIImage, aspectRatio: Double)?
    let onVisiblePageChanged: (Int) -> Void
    let onPageAspectRatio: (Int, Double) -> Void
    let onToggleOverlay: () -> Void
    let onJogStep: (Int) -> Void
    let onJogEnded: () -> Void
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
        view.imageProvider = imageProvider
        view.onVisiblePageChanged = onVisiblePageChanged
        view.onPageAspectRatio = onPageAspectRatio
        view.onToggleOverlay = onToggleOverlay
        view.onJogStep = onJogStep
        view.onJogEnded = onJogEnded
        view.onNextChapter = onNextChapter
        view.onPreviousChapter = onPreviousChapter

        view.configure(
            chapterId: chapterId,
            pageCount: pageCount,
            pageStates: pageStates,
            pageAspectRatios: pageAspectRatios,
            widthRatio: widthRatio
        )

        if let jumpRequest {
            view.handleJumpRequest(pageIndex: jumpRequest.pageIndex, token: jumpRequest.token)
        }

        if wasLocked && !isControlsLocked {
            DispatchQueue.main.async {
                view.setNeedsFocusUpdate()
                view.updateFocusIfNeeded()
            }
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
            }
            #if canImport(GameController)
            jogTracker.isPaused = isControlsLocked
            #endif
        }
    }

    var isJogWheelEnabled: Bool = true {
        didSet {
            #if canImport(GameController)
            jogTracker.isEnabled = isJogWheelEnabled
            #endif
        }
    }

    var imageProvider: (@MainActor (Int) async -> (image: UIImage, aspectRatio: Double)?)?
    var onVisiblePageChanged: ((Int) -> Void)?
    var onPageAspectRatio: ((Int, Double) -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?
    var onNextChapter: (() -> Void)?
    var onPreviousChapter: (() -> Void)?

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
    private var lastReportedPage: Int = 0

    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var lastPanTranslationY: CGFloat = 0
    private var velocityY: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0

    #if canImport(GameController)
    private lazy var jogTracker = SiriRemoteJogWheelTracker()
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.backgroundColor = .black
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        // Disable built-in UIKit scrollView pan so our unified pan gesture handles natural & traditional identically.
        scrollView.isScrollEnabled = false
        scrollView.delegate = self
        addSubview(scrollView)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.distribution = .fill
        stackView.spacing = 0
        scrollView.addSubview(stackView)

        let widthConstraint = stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, multiplier: 1.0)
        stackWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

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
        jogTracker.onJogStep = { [weak self] delta in
            self?.onJogStep?(delta)
        }
        jogTracker.onJogEnded = { [weak self] in
            self?.onJogEnded?()
        }
        jogTracker.start()
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFocused: Bool {
        !isControlsLocked
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        recalculateAllSlotHeights()
    }

    func teardown() {
        stopMomentum()
        cancelAllImageTasks()
        #if canImport(GameController)
        jogTracker.stop()
        #endif
    }

    func configure(
        chapterId: String,
        pageCount: Int,
        pageStates: [Int: ReaderPageLoadState],
        pageAspectRatios: [Int: Double],
        widthRatio: Double
    ) {
        let ratioChanged = abs(self.widthRatio - widthRatio) > 0.001
        let chapterChanged = self.currentChapterId != chapterId || self.pageCount != pageCount

        self.widthRatio = WebtoonWidthPreset.clampedRatio(widthRatio)
        for (idx, ratio) in pageAspectRatios where ratio > 0 {
            knownAspectRatios[idx] = ratio
        }

        if ratioChanged, let existingConstraint = stackWidthConstraint {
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
        } else if ratioChanged {
            recalculateAllSlotHeights()
        }

        syncSlotStates(pageStates: pageStates)
    }

    func handleJumpRequest(pageIndex: Int, token: UUID) {
        guard lastJumpToken != token else { return }
        lastJumpToken = token
        scrollToPage(index: pageIndex, animated: false)
    }

    private func rebuildSlots(chapterId: String, pageCount: Int, initialRatios: [Int: Double]) {
        stopMomentum()
        cancelAllImageTasks()
        loadedImageIndices.removeAll()
        measuredAspectRatioIndices.removeAll()
        knownAspectRatios = initialRatios
        currentChapterId = chapterId
        self.pageCount = pageCount
        lastReportedPage = 0

        for slot in slots {
            stackView.removeArrangedSubview(slot)
            slot.removeFromSuperview()
        }
        slots.removeAll()
        slotHeightConstraints.removeAll()

        let targetWidth = currentColumnWidth
        for index in 0..<pageCount {
            let slot = WebtoonSlotView(pageNumber: index + 1)
            let aspect = knownAspectRatios[index] ?? 0.72
            let height = max(1, round(targetWidth / CGFloat(aspect)))
            let heightConstraint = slot.heightAnchor.constraint(equalToConstant: height)
            heightConstraint.isActive = true

            stackView.addArrangedSubview(slot)
            slots.append(slot)
            slotHeightConstraints.append(heightConstraint)
        }

        scrollView.setContentOffset(.zero, animated: false)
        updateVisibleWindowImages()
    }

    private var currentColumnWidth: CGFloat {
        let baseWidth = bounds.width > 0 ? bounds.width : 1920
        return max(240, floor(baseWidth * CGFloat(widthRatio)))
    }

    private func recalculateAllSlotHeights() {
        guard !slots.isEmpty else { return }
        let targetWidth = currentColumnWidth
        for index in slots.indices {
            let aspect = knownAspectRatios[index] ?? 0.72
            let expectedHeight = max(1, round(targetWidth / CGFloat(aspect)))
            if abs(slotHeightConstraints[index].constant - expectedHeight) > 0.5 {
                slotHeightConstraints[index].constant = expectedHeight
            }
        }
    }

    private func syncSlotStates(pageStates: [Int: ReaderPageLoadState]) {
        for index in slots.indices {
            let state = pageStates[index] ?? .idle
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
        updateVisibleWindowImages()
    }

    private func updateVisibleWindowImages() {
        guard !slots.isEmpty else { return }
        let centerIndex = computeCurrentVisiblePageIndex()
        let keepLower = max(0, centerIndex - 3)
        let keepUpper = min(slots.count - 1, centerIndex + 5)

        for idx in loadedImageIndices where idx < keepLower || idx > keepUpper {
            slots[idx].clearImageForReuse()
            loadedImageIndices.remove(idx)
            activeImageTasks[idx]?.cancel()
            activeImageTasks[idx] = nil
        }

        for idx in keepLower...keepUpper {
            if slots[idx].imageView.image == nil && activeImageTasks[idx] == nil {
                loadImageIfVisibleOrNearby(index: idx)
            }
        }
    }

    private func loadImageIfVisibleOrNearby(index: Int) {
        guard index >= 0, index < slots.count else { return }
        guard let provider = imageProvider else { return }
        let centerIndex = computeCurrentVisiblePageIndex()
        guard index >= max(0, centerIndex - 3) && index <= min(slots.count - 1, centerIndex + 5) else {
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
            let previousAspect = self.knownAspectRatios[index] ?? 0.72
            let needsMeasure = !self.measuredAspectRatioIndices.contains(index)
            if ratio > 0, (needsMeasure || abs(previousAspect - ratio) > 0.0005) {
                self.measuredAspectRatioIndices.insert(index)
                let oldHeight = self.slotHeightConstraints[index].constant
                let newHeight = max(1, round(self.currentColumnWidth / CGFloat(ratio)))
                self.knownAspectRatios[index] = ratio
                self.slotHeightConstraints[index].constant = newHeight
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
        layoutIfNeeded()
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

    // MARK: - Smooth Touch Pan + Inertial Momentum

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard !isControlsLocked else { return }

        // Natural: swipe up (negative translation) -> move viewport down (+offsetY).
        // Traditional: swipe down (positive translation) -> move viewport down (+offsetY).
        let directionSign: CGFloat = (scrollDirection == .natural) ? -1.0 : 1.0

        switch recognizer.state {
        case .began:
            stopMomentum()
            lastPanTranslationY = recognizer.translation(in: self).y
        case .changed:
            let currentY = recognizer.translation(in: self).y
            let delta = (currentY - lastPanTranslationY) * directionSign * 1.35
            lastPanTranslationY = currentY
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
            case .downArrow, .select:
                didHandle = true
                stopMomentum()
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

    init(pageNumber: Int) {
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
        statusLabel.isHidden = false
    }
}
#endif
