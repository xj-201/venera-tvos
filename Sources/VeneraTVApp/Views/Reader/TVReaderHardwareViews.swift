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
    // MARK: - WP-12 方案 3：保留延迟双击区分，只优化间隔与提示
    //
    // 产品决策（已确认）：**不**改成「单击立即翻页 + 双击撤销」（方案 1），
    // **不**把缩放迁到独立 HUD（方案 2）。保留「先等一个窗口确认不是双击，再翻页」
    // 这套机制；本类型只在这个框架内优化间隔取值与等待期间的提示回调。
    //
    // 关键设计：把旧实现里混为一个的「窗口」拆成两个**不同**的量。
    // 旧代码用同一个 0.28 既判断「两次按压算不算双击」，又决定「单击要等多久」，
    // 于是两者被绑死：想让双击好按就得让翻页等很久，想让翻页快就变得难以双击。
    // 拆开之后两个诉求可以各自取合适的值：
    //
    //   识别窗（recognition）：两次按压间隔 ≤ 0.20s 才算双击。
    //   提交延迟（commit）   ：孤立单击等 0.24s 再真正翻页。
    //
    // 硬性不变式：commit ≥ recognition。否则第二次按压可能在单击已经翻页之后才到达，
    // 变成「先翻一页、再放大」——那正是要修的毛病。
    //
    // 为什么这样能同时满足两条验收要求：
    // - 「快速连续翻页不会意外缩放」：识别窗从 0.28s 压到 0.20s，正常连打节奏
    //   （≥0.21s/页）不再落进双击判定；提交之后紧随到来的按压由续翻窗（0.25s）接管。
    // - 「双击仍要可靠可用」：识别窗覆盖有意双击的常见上界（0.12–0.20s）；
    //   放大态单独保留原 0.28s 窗口，退出放大比以前更好按。

    /// 双击**识别窗**：两次 select 抬起的间隔在此之内才判为双击。
    ///
    /// 取值 0.20s 的依据：
    /// - 有意双击的两次抬起间隔常见为 0.12–0.20s（Siri Remote 是实体按压，
    ///   pressesEnded 在抬起时才到达），0.20s 正好覆盖这个上界。
    /// - 真实「快速连续翻页」的节奏通常 ≥0.21s/页（约 4–5 页/秒已是极限）。
    ///   识别窗压到 0.20s 后，这类连打不再被判成双击 —— 这是把「快速翻页误缩放」
    ///   从根上修掉的关键：旧实现用 0.28s，把 0.21–0.28s 这段正常连打也吞成双击。
    /// - 没取 0.18s 或更短：会把一部分正常的 0.19–0.20s 双击漏判成两次翻页，
    ///   违背「不得短到无法可靠区分双击」。
    ///
    /// 真机若「有意双击偶尔不缩放」→ 上调到 0.22（同时把 commit 提到 0.26）；
    /// 若「快速翻页仍偶发缩放」→ 下调到 0.18（commit 保持 ≥ 识别窗）。
    private static let doublePressRecognitionInterval: TimeInterval = 0.20

    /// 孤立单击的**提交延迟**：等这么久确认不是双击，再真正翻页。
    ///
    /// 取 0.24s（原 0.28s，缩短 40ms / 14%）的依据：
    /// - 单击翻页的感知延迟从「接近 0.3s」降到 0.24s。0.24s 仍在「按下即有反应」的
    ///   量级内（常见 UI 即时反馈阈值约 0.1–0.25s），0.28s 已明显越过该阈值。
    /// - 必须 ≥ 识别窗（0.20s），留 40ms 余量吸收主线程调度抖动：即使识别窗末尾
    ///   到达的第二按被判定为双击，第一次按压也还没有翻页，不会出现「翻页 + 放大」。
    /// - 等待期间有非阻塞提示（见 onPending），用户能感知「单击已生效、正在确认」，
    ///   因此 0.24s 的等待不再显得「没反应」。
    private static let singleCommitDelay: TimeInterval = 0.24

    /// 放大态（`isDoubleOnly`）使用的识别窗，**保持原实现的 0.28s**。
    ///
    /// 放大态下单击没有任何动作，不存在「单击要等多久」的诉求，因此没有理由收紧：
    /// 这里唯一的用户动作是「双击退出放大」，窗口越宽越好按。收紧到 0.20s 只会让
    /// 退出放大变难，与本次优化的目标（改善翻页手感）无关，属于不该动的行为。
    private static let doubleOnlyRecognitionInterval: TimeInterval = 0.28

    /// 单次物理按压的去抖下限。
    ///
    /// 这不是用户可感知的双击阈值。遥控器/系统对**同一次**物理按压的重复投递几乎
    /// 同帧到达（远小于 50ms），而人类最快的双击间隔也在 100ms 以上，80ms 落在两者
    /// 之间：既能吞掉重复帧，又不会误伤真正的快速双击。
    ///
    /// 旧实现没有这层保护：这类重复帧会直接命中「第二次按压 → 双击」分支，表现为
    /// **用户只按了一下，却既没翻页、画面又莫名放大**。现在它被吞掉，并且**不取消**
    /// 已登记的单击 —— 那次按压仍会在延迟结束时正常翻页。
    private static let duplicatePressGuard: TimeInterval = 0.08

    /// 翻页提交后的「续翻」窗。
    ///
    /// 作用有两层：
    /// 1. **正确性**：单击提交时会把 lastPressTimestamp 清零，于是下一次按压又从零计时。
    ///    若用户以小于识别窗的间隔连打，序列会变成「提交 → 新按压 A → 很快按压 B →
    ///    B 落在识别窗内 → 判成双击 → 放大」。本窗把「提交之后紧随到来的按压」直接当
    ///    续翻，切断这条误判路径。
    /// 2. **手感**：续翻不再重新等一次 0.24s 提交延迟，连打时翻页跟手。
    ///
    /// 取值 0.25s，**必须严格大于识别窗 0.20s**。这给出可证明的行为边界：
    /// - 任何「逃出续翻窗」的按压，距上次按压/提交必然 ≥ 0.25s > 0.20s，
    ///   因此**不可能**被判成双击；
    /// - 于是「双击缩放」的成立条件是确定的：第一按距上次翻页 ≥ 0.25s，
    ///   且两按间隔 ≤ 0.20s。不存在「既像续翻又像双击」的歧义区。
    ///
    /// 为什么不会造成「先翻页、再放大」：有意双击的第二按必须落在识别窗（0.20s）内，
    /// 而提交延迟是 0.24s —— 第二按必然发生在提交**之前**，那时 cancel() 会取消尚未
    /// 生效的翻页，页不会先翻过去。
    ///
    /// 明确代价（有意为之，已写进真机验收清单）：**刚翻过一页的 0.25s 内双击不缩放**，
    /// 这两下会被当成两次续翻。取 0.25 而不是更大值，就是为了把这个代价压到
    /// 「翻页 → 看清这一页 → 决定放大」的自然停顿以下，正常使用基本感知不到；
    /// 而两个方向的误判代价不对称：误缩放会在快速翻页时突然打断阅读，少一次放大只是
    /// 稍等再点。
    private static let flipLockInterval: TimeInterval = 0.25

    private var pendingSingleTask: Task<Void, Never>?
    /// 已登记但尚未提交的那次单击是否属于「翻页」语义（用于决定提交后是否更新续翻窗）。
    private var pendingSingleCommitsTurn: Bool = true
    private var lastPressTimestamp: TimeInterval = 0
    /// 最近一次翻页**真正提交**（onSingle 已生效）的时间戳；0 表示尚未翻过页。
    private var lastCommittedTurnTimestamp: TimeInterval = 0

    /// - Parameter commitsTurn: 本次按压提交后是否视为「翻了一页」并开启续翻窗。
    ///   正常翻页为 true；失败页重试等非翻页动作为 false —— 重试提交后清空
    ///   （不更新）`lastCommittedTurnTimestamp`，避免重试后 0.25s 内的下一次 select
    ///   落入 Branch④ 直接执行 onNextPage，表现为「刚按重试马上又翻走」。
    /// - Parameter onPending: 单击已登记、正在等待双击确认时**立即**回调，参数是本次
    ///   等待的时间窗。供上层做非阻塞提示（不新增可聚焦元素、不拦截按键、不改变
    ///   单击/双击语义）。放大态（isDoubleOnly）没有单击动作，不会回调。
    func handleSelectPress(
        isDoubleOnly: Bool,
        commitsTurn: Bool = true,
        onPending: (@MainActor (TimeInterval) -> Void)? = nil,
        onSingle: @escaping @MainActor () -> Void,
        onDouble: @escaping @MainActor () -> Void
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = lastPressTimestamp > 0 ? now - lastPressTimestamp : .infinity

        // ① 重复帧 / 按住抖动：不翻页、不缩放，也不取消已登记的单击。
        if elapsed < Self.duplicatePressGuard {
            return
        }

        // ② 放大态：单击没有动作，只有窗口内的第二次按压才退出放大。
        //    这里保持原实现的 0.28s 窗口 —— 该模式没有单击动作，收紧只会让退出放大变难。
        if isDoubleOnly {
            if pendingSingleTask != nil || elapsed <= Self.doubleOnlyRecognitionInterval {
                cancel()
                onDouble()
                return
            }
            lastPressTimestamp = now
            return
        }

        // ③ 已登记但还没提交的单击：窗口内到来即双击；否则先把那一页补翻出去，
        //    再让本次按压走④（续翻），两按各翻一页，不丢页也不误缩放。
        if pendingSingleTask != nil {
            if elapsed <= Self.doublePressRecognitionInterval {
                cancel()
                onDouble()
                return
            }
            // 窗口已过、只是任务还没被主线程调度到：它本来就该生效，先补发这一页。
            // 不补发的话，连打时按 0.21–0.24s 节奏会出现「按了没反应」。
            // 补发的那次若是重试（非翻页语义），不开启续翻窗。
            let previousCommitsTurn = pendingSingleCommitsTurn
            cancel()
            onSingle()
            lastCommittedTurnTimestamp = previousCommitsTurn ? now : 0
        }

        // ④ 续翻：刚刚翻完一页（无论是上一次按压正常提交，还是③里补发的那一页），
        //    而用户还在连打 —— 本次按压直接翻页，不参与双击判定。
        //
        // 这条分支是「快速连续翻页不会意外缩放」的结构性保证，必须存在：③提交后会
        // 把 lastPressTimestamp 清零，下一次按压又从零计时。若用户以小于识别窗的间隔
        // 连打，序列会变成「提交 → 按压 A → 很快按压 B → B 落进识别窗 → 双击」，
        // 于是翻着翻着突然放大。
        //
        // 安全性由 flipLockInterval（0.25）> doublePressRecognitionInterval（0.20）保证：
        // 一旦本分支生效过，之后任何逃出它的按压，其距上次按压/提交的间隔必然
        // ≥ 0.25s > 0.20s，因此不可能再被判成双击。
        //
        // 精确的保证范围（写进报告，不夸大）：**节奏 ≥0.21s/页 的连续翻页永不缩放**。
        // 比这更快的「乱按」（<0.20s/页，约 5 页/秒以上）在第一次提交发生前仍可能被
        // 判成双击 —— 这是延迟双击机制本身的下限：第二次按压到来时，程序还没有任何
        // 「用户在连打」的证据。要彻底消除只能改成方案 1（单击立即翻页），产品已否决。
        if lastCommittedTurnTimestamp > 0,
           now - lastCommittedTurnTimestamp < Self.flipLockInterval {
            lastPressTimestamp = now
            lastCommittedTurnTimestamp = commitsTurn ? now : 0
            onSingle()
            return
        }

        // ⑤ 窗口内到来 → 双击（含「翻完一页后停一下再双击放大」这个正常用法）。
        if elapsed <= Self.doublePressRecognitionInterval {
            // 先清状态再回调：放大切换会同步改 isZoomed，那边的 didSet 也会 cancel，
            // 这里显式清一次是为了不依赖调用方的副作用。
            cancel()
            onDouble()
            return
        }

        // ⑥ 孤立单击：登记并等待，窗口走完没有第二按就翻页。
        lastPressTimestamp = now
        pendingSingleCommitsTurn = commitsTurn
        let delay = Self.singleCommitDelay
        onPending?(delay)
        pendingSingleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pendingSingleTask = nil
            self.pendingSingleCommitsTurn = true
            self.lastPressTimestamp = 0
            // 重试（commitsTurn == false）提交后不开启续翻窗：清空时间戳。
            self.lastCommittedTurnTimestamp = commitsTurn ? ProcessInfo.processInfo.systemUptime : 0
            onSingle()
        }
    }

    /// 清空全部判定状态（含续翻窗）。
    ///
    /// 调用时机：HUD 打开 / 进入或退出放大 / 时间线预览 / 视图拆除 —— 这些时刻用户
    /// 都已离开当前翻页语境，不该让旧的按压时间戳继续影响双击判定。
    func cancel() {
        pendingSingleTask?.cancel()
        pendingSingleTask = nil
        pendingSingleCommitsTurn = true
        lastPressTimestamp = 0
        lastCommittedTurnTimestamp = 0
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
    /// ORCH-02（分页模式）：当前显示页中处于失败态的页索引。非空时单击 select
    /// 的语义由「翻到下一页」切换为「重试该页」，与条漫模式 pressesEnded 中的
    /// 同名分支及失败占位图里的「重试该页」按钮对齐；双击仍为缩放。
    let failedPageIndices: [Int]
    /// ORCH-02（分页模式）：复用 ReaderViewModel.retryPage(at:)，不新增加载路径。
    let onRetryPage: (Int) -> Void
    let onToggleOverlay: () -> Void
    let onToggleZoom: () -> Void
    let onZoomPanDelta: (CGSize) -> Void
    let onZoomStepPan: (CGSize) -> Void
    let onJogStep: (Int) -> Void
    let onJogEnded: () -> Void
    let onTimelinePreviewStep: (Int) -> Void
    let onConfirmTimelinePreview: () -> Void
    /// WP-12：单击已登记、正在等待双击判定时回调（参数为等待时间窗，秒）。
    /// 只用于非阻塞的视觉反馈，不改变单击/双击语义。
    let onSelectPending: (TimeInterval) -> Void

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
        view.failedPageIndices = failedPageIndices
        view.onRetryPage = onRetryPage
        view.onToggleOverlay = onToggleOverlay
        view.onToggleZoom = onToggleZoom
        view.onZoomPanDelta = onZoomPanDelta
        view.onZoomStepPan = onZoomStepPan
        view.onJogStep = onJogStep
        view.onJogEnded = onJogEnded
        view.onTimelinePreviewStep = onTimelinePreviewStep
        view.onConfirmTimelinePreview = onConfirmTimelinePreview
        view.onSelectPending = onSelectPending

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
    /// ORCH-02：当前显示页中处于失败态的索引，由 SwiftUI 侧随 pageStates 同步。
    /// 仅影响 select 的单击语义，不改方向键 / 翻滚 / 缩放 / playPause 行为。
    var failedPageIndices: [Int] = []
    /// ORCH-02：失败页重试入口。复用 ReaderViewModel.retryPage(at:)，不新增加载路径。
    var onRetryPage: ((Int) -> Void)?
    var onToggleOverlay: (() -> Void)?
    var onToggleZoom: (() -> Void)?
    var onZoomPanDelta: ((CGSize) -> Void)?
    var onZoomStepPan: ((CGSize) -> Void)?
    var onJogStep: ((Int) -> Void)?
    var onJogEnded: (() -> Void)?
    var onTimelinePreviewStep: ((Int) -> Void)?
    var onConfirmTimelinePreview: (() -> Void)?
    /// WP-12：单击等待双击判定时通知上层做非阻塞提示。
    var onSelectPending: ((TimeInterval) -> Void)?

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
                    // 放大态下单击没有延迟动作（只等双击退出放大），因此不触发等待提示。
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
                // ORCH-02：当前显示页处于失败态时，单击 = 重试该页（与条漫模式的
                // 同名分支及「重试该页」按钮语义对齐），双击仍为缩放。焦点始终在
                // 控制层上，失败占位图里的按钮无需成为可聚焦元素，方向键翻页、
                // playPause、放大与时间轴预览行为完全不变。
                if !failedPageIndices.isEmpty {
                    let failedIndices = failedPageIndices
                    selectDetector.handleSelectPress(
                        isDoubleOnly: false,
                        commitsTurn: false,
                        onPending: { [weak self] window in
                            self?.onSelectPending?(window)
                        },
                        onSingle: { [weak self] in
                            failedIndices.forEach { self?.onRetryPage?($0) }
                        },
                        onDouble: { [weak self] in
                            self?.onToggleZoom?()
                        }
                    )
                    break
                }
                selectDetector.handleSelectPress(
                    isDoubleOnly: false,
                    onPending: { [weak self] window in
                        self?.onSelectPending?(window)
                    },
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
    /// ORCH-02：条漫失败页重试入口。
    let onRetryPage: (Int) -> Void
    /// WP-12：单击已登记、正在等待双击判定时回调（参数为等待时间窗，秒）。
    let onSelectPending: (TimeInterval) -> Void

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
        view.onRetryPage = onRetryPage
        view.onSelectPending = onSelectPending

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
    /// ORCH-02：条漫失败页重试。复用 ReaderViewModel.retryPage(at:)，不新增加载路径。
    var onRetryPage: ((Int) -> Void)?
    /// WP-12：单击等待双击判定时通知上层做非阻塞提示。
    var onSelectPending: ((TimeInterval) -> Void)?
    /// ORCH-02：最近一次 configure 收到的页状态快照，只读，用于 select 键判定。
    private var lastKnownPageStates: [Int: ReaderPageLoadState] = [:]

    private let zoomContainerView = UIView()
    private let scrollView = UIScrollView()

    private var currentChapterId: String = ""
    private var pageCount: Int = 0
    private var widthRatio: Double = 1.0

    // WP-09B：固定容量复用池。真实 WebtoonSlotView 数量恒为 capacity，与章节页数无关。
    // `slotViews` 是池；`slotViewByIndex` 只记录当前 materialization 窗口内的绑定。
    private var slotViews: [WebtoonSlotView] = []
    private var slotViewByIndex: [Int: WebtoonSlotView] = [:]
    private var materializedWindow: ReaderWindowPolicy.Window = .empty

    // 每页高度与顶部 Y 用轻量 CGFloat 数值数组保存（不是 UIView，也不是约束）。
    // 它们撑起 contentSize、供 O(log n) 定位可见页，O(pageCount) 仅是数值内存。
    private var slotHeights: [CGFloat] = []   // index -> 高度
    private var slotMinYs: [CGFloat] = []     // index -> 顶部 Y（前缀和）

    private var knownAspectRatios: [Int: Double] = [:]
    private var measuredAspectRatioIndices: Set<Int> = []
    private var activeImageTasks: [Int: Task<Void, Never>] = [:]
    private var loadedImageIndices: Set<Int> = []
    private var lastJumpToken: UUID?
    private var pendingJumpRequest: (pageIndex: Int, token: UUID)?
    private var lastReportedPage: Int = 0

    // WP-09A: layout change versions. `widthVersion` follows the resolved
    // column width (widthRatio + bounds.width); `ratioVersion` follows the
    // per-page aspect ratios. `applied*` record what slotHeights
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

        NSLayoutConstraint.activate([
            zoomContainerView.topAnchor.constraint(equalTo: topAnchor),
            zoomContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            zoomContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            zoomContainerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: zoomContainerView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: zoomContainerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: zoomContainerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: zoomContainerView.bottomAnchor)
        ])

        // WP-09B：固定容量池只建一次，生命周期与容器一致。容量取 materialization
        // 窗口的最大宽度（保留窗口 + 两侧余量），因此任意滚动位置都够绑定，且从不
        // 随章节页数增长。槽位用 frame 定位在 scrollView 的 content 坐标系。
        let capacity = ReaderWindowPolicy.retainBeforeCenter
            + ReaderWindowPolicy.retainAfterCenter + 1
            + 2 * ReaderWindowPolicy.materializationMargin
        for _ in 0..<capacity {
            let slot = WebtoonSlotView(pageNumber: 0)
            slot.isHidden = true
            scrollView.addSubview(slot)
            slotViews.append(slot)
        }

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
        // longer walks every slot height on the chapter.
        recalculateSlotHeightsIfNeeded()
        // 幂等且廉价：bounds 变化时刷新 contentSize 与窗口内槽位的居中/高度。
        layoutMaterializedSlots()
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

        // 列宽变化由 recalculateSlotHeightsIfNeeded() 内的 syncColumnWidthVersion()
        // 探测并触发全量重算；槽宽/槽高与 contentSize 由 layoutMaterializedSlots 统一写入。

        if chapterChanged {
            rebuildSlots(chapterId: chapterId, pageCount: pageCount, initialRatios: pageAspectRatios)
        } else {
            // A full recomputation is justified only by a column-width change.
            let didFullRecalc = recalculateSlotHeightsIfNeeded()
            if !didFullRecalc && !changedRatioIndices.isEmpty {
                // Ratio-only arrival: refresh just the affected slots.
                let indices = ReaderWindowPolicy.indicesNeedingHeightUpdate(
                    changedRatioIndices: changedRatioIndices,
                    count: pageCount
                )
                updateSlotHeights(for: indices)
                appliedRatioVersion = ratioVersion
            }
        }

        // ORCH-02：保存一份页状态，供 select 键判断「当前可见页是否失败」。
        // 只读引用，不参与任何加载决策。
        lastKnownPageStates = pageStates

        syncSlotStates(pageStates: pageStates)
        attemptPendingJumpIfReady()
    }

    private func attemptPendingJumpIfReady() {
        guard let pending = pendingJumpRequest else { return }
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        guard pending.pageIndex >= 0, pending.pageIndex < pageCount,
              slotMinYs.indices.contains(pending.pageIndex) else {
            pendingJumpRequest = nil
            lastJumpToken = pending.token
            return
        }

        recalculateSlotHeightsIfNeeded()
        layoutMaterializedSlots()

        guard scrollView.contentSize.height > 0 else { return }
        // slotMinYs 在重建时即可用（无需等待 Auto Layout 把 frame 落位）。
        if pending.pageIndex > 0 && slotMinYs[pending.pageIndex] <= 0 && scrollView.contentSize.height > scrollView.bounds.height {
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

        // 解绑所有复用视图回到池中；视图对象不销毁，数量恒定为池容量。
        recycleAllMaterializedSlots()

        // 新槽位按当前宽度/比例构建，版本即已反映，无需再触发全量重算。
        syncColumnWidthVersion()
        appliedWidthVersion = widthVersion
        appliedRatioVersion = ratioVersion
        lastAppliedWindow = .empty
        materializedWindow = .empty

        // 轻量数值数组：默认高度按 0.72 比例，再覆盖已知比例的页。
        // O(pageCount) 只是 CGFloat 数值内存，不创建 UIView / 约束。
        let targetWidth = Double(currentColumnWidth)
        let defaultHeight = CGFloat(ReaderWindowPolicy.slotHeight(
            columnWidth: targetWidth, aspectRatio: nil
        ))
        slotHeights = Array(repeating: defaultHeight, count: pageCount)
        for (idx, ratio) in initialRatios where idx >= 0 && idx < pageCount {
            slotHeights[idx] = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: targetWidth, aspectRatio: ratio
            ))
        }
        rebuildSlotMinYs()

        scrollView.setContentOffset(.zero, animated: false)
        if pendingJumpRequest == nil {
            syncMaterializedWindow()
            updateVisibleWindowImages()
        }
        layoutMaterializedSlots()
    }

    // MARK: - WP-09B slot 池 / 轻量高度布局

    /// 由 slotHeights 顺序累加得到每页顶部 Y（前缀和）。
    /// 整章重建，O(pageCount)。只用于**确实全部高度都可能变化**的路径：
    /// 章节切换（`rebuildSlots`）与列宽档位变化（`recalculateAllSlotHeights`）。
    /// 单页 / 少量页高度变化的路径一律走 `updateSlotMinYsSuffix(from:)`。
    private func rebuildSlotMinYs() {
        slotMinYs = Array(repeating: 0, count: slotHeights.count)
        var running: CGFloat = 0
        for i in slotHeights.indices {
            slotMinYs[i] = running
            running += slotHeights[i]
        }
    }

    /// 从 `firstChanged` 起只修正受影响的后缀，而不是整章重建。
    ///
    /// `slotMinYs[firstChanged]` 只依赖它**之前**的页高，所以当且仅当
    /// `slotHeights[firstChanged]` 变化时它保持不变；因此可以把它当作锚点，
    /// 顺着往后重写。调用方必须已经写完 `slotHeights` 的新值。
    ///
    /// - Parameter firstChanged: 本次第一个高度真正被改写的索引。
    private func updateSlotMinYsSuffix(from firstChanged: Int) {
        guard slotMinYs.count == slotHeights.count,
              slotHeights.indices.contains(firstChanged) else {
            // 数组长度不同步（理论上不可达）时退回整章重建，宁可慢也不写错。
            rebuildSlotMinYs()
            return
        }
        var running = slotMinYs[firstChanged]
        for i in firstChanged..<slotHeights.count {
            slotMinYs[i] = running
            running += slotHeights[i]
        }
    }

    private var totalContentHeight: CGFloat {
        guard let lastY = slotMinYs.last, let lastHeight = slotHeights.last else { return 0 }
        return lastY + lastHeight
    }

    /// 把 materialization 窗口内的槽位绑定为真实视图并用 frame 定位；
    /// contentSize 由数值前缀和撑起，窗口外没有任何 UIView / 约束。
    private func layoutMaterializedSlots() {
        let columnWidth = currentColumnWidth
        scrollView.contentSize = CGSize(width: columnWidth, height: totalContentHeight)
        guard !slotViewByIndex.isEmpty else { return }
        let originX = max(0, (bounds.width - columnWidth) / 2)
        for (idx, slot) in slotViewByIndex {
            guard slotHeights.indices.contains(idx), slotMinYs.indices.contains(idx) else { continue }
            slot.frame = CGRect(
                x: originX,
                y: slotMinYs[idx],
                width: columnWidth,
                height: slotHeights[idx]
            )
        }
    }

    /// 回收单个索引：清图、取消图片任务、解除绑定并隐藏放回池中。
    /// 同时清除已应用状态，保证滑回时 `.failed` 等状态会被重新应用而非停留在 loading。
    private func recycleSlot(at index: Int) {
        guard let slot = slotViewByIndex.removeValue(forKey: index) else { return }
        loadedImageIndices.remove(index)
        activeImageTasks[index]?.cancel()
        activeImageTasks[index] = nil
        appliedSlotStates.removeValue(forKey: index)
        slot.clearImageForReuse()
        slot.isHidden = true
    }

    private func recycleAllMaterializedSlots() {
        for idx in Array(slotViewByIndex.keys) {
            recycleSlot(at: idx)
        }
        materializedWindow = .empty
    }

    /// 让真实视图窗口跟随可见中心：回收滑出的、为进入的绑定空闲视图。
    private func syncMaterializedWindow() {
        let target = ReaderWindowPolicy.materializationRange(
            centerIndex: effectiveVisiblePageIndex,
            count: pageCount
        )
        guard target.isValid else {
            recycleAllMaterializedSlots()
            layoutMaterializedSlots()
            return
        }
        guard target != materializedWindow else { return }

        for idx in Array(slotViewByIndex.keys) where !target.contains(idx) {
            recycleSlot(at: idx)
        }
        var exhausted = false
        for idx in target.lower...target.upper where slotViewByIndex[idx] == nil {
            guard let slot = slotViews.first(where: { $0.isHidden }) else {
                // 池耗尽 = 「池容量 >= materializationRange 最大宽度」不变式被破坏。
                // 绝不能此时提交 materializedWindow：否则下次 target == materializedWindow
                // 会直接 return，该索引永远不会被补绑（静默降级）。
                exhausted = true
                break
            }
            slot.bind(pageNumber: idx + 1)  // 0-based slot -> 1-based 页码
            slot.isHidden = false
            slotViewByIndex[idx] = slot
        }
        // 不提交窗口 -> 下一轮 sync 会再次尝试补绑剩余索引。
        assert(
            !exhausted,
            "webtoon slot pool exhausted: capacity must be >= materializationRange width"
        )
        guard !exhausted else {
            layoutMaterializedSlots()
            return
        }
        materializedWindow = target
        // 新绑定的槽位立即落到正确 Y，避免两次 layoutSubviews 之间闪现在原点。
        layoutMaterializedSlots()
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
        guard !slotHeights.isEmpty else { return }
        let targetWidth = Double(currentColumnWidth)
        var firstChanged: Int?
        for index in indices {
            guard slotHeights.indices.contains(index) else { continue }
            let proposed = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: targetWidth,
                aspectRatio: knownAspectRatios[index]
            ))
            if ReaderWindowPolicy.heightNeedsUpdate(
                current: Double(slotHeights[index]),
                proposed: Double(proposed)
            ) {
                slotHeights[index] = proposed
                firstChanged = min(firstChanged ?? index, index)
            }
        }
        // 只有真正写入了新高度才需要修前缀和，且只修受影响的后缀（不做整章重建）。
        if let firstChanged {
            updateSlotMinYsSuffix(from: firstChanged)
        }
        layoutMaterializedSlots()
    }

    /// 列宽档位变化：整章高度都可能变化，这里保留 O(pageCount) 的整章前缀和重建。
    /// 宽度档位切换后重算全部槽高。
    ///
    /// 关键：全列槽高变化会同时改变每一页的累积 Y 坐标，若 contentOffset 保持原值，
    /// 用户会落到完全不同的页（实测：每个档位固定跳到某一页）。因此这里必须先把
    /// 「当前阅读位置」记成 (页号 + 页内比例)，重算后再还原——与 P1-1 的单页补偿
    /// 是同一类问题，但触发源是整列变宽而非单页变高。
    private func recalculateAllSlotHeights() {
        guard !slotHeights.isEmpty else { return }

        // 1) 重算前记录阅读位置：当前可见页 + 该页内的相对偏移比例。
        //    用比例而非绝对 Y，因为重算后该页高度也会变。
        let anchor = currentReadingAnchor()

        // 2) 按新列宽重算每一页槽高。
        let targetWidth = Double(currentColumnWidth)
        for index in slotHeights.indices {
            let proposed = CGFloat(ReaderWindowPolicy.slotHeight(
                columnWidth: targetWidth,
                aspectRatio: knownAspectRatios[index]
            ))
            if ReaderWindowPolicy.heightNeedsUpdate(
                current: Double(slotHeights[index]),
                proposed: Double(proposed)
            ) {
                slotHeights[index] = proposed
            }
        }
        rebuildSlotMinYs()
        layoutMaterializedSlots()

        // 3) 按新的 slotMinYs 把 contentOffset 还原到同一页的同一相对位置。
        restoreReadingAnchor(anchor)
    }

    /// 当前阅读位置：可见页索引 + 页内相对偏移（0…1）。
    /// 页高为 0 或索引越界时返回 nil，调用方跳过还原。
    private struct ReadingAnchor {
        let pageIndex: Int
        let intraPageFraction: CGFloat
    }

    private func currentReadingAnchor() -> ReadingAnchor? {
        let index = effectiveVisiblePageIndex
        guard index >= 0, index < pageCount,
              slotMinYs.indices.contains(index),
              slotHeights.indices.contains(index) else { return nil }
        let pageTop = slotMinYs[index]
        let pageHeight = slotHeights[index]
        guard pageHeight > 0 else { return nil }
        let offsetInPage = scrollView.contentOffset.y - pageTop
        let fraction = min(max(offsetInPage / pageHeight, 0), 1)
        return ReadingAnchor(pageIndex: index, intraPageFraction: fraction)
    }

    private func restoreReadingAnchor(_ anchor: ReadingAnchor?) {
        guard let anchor,
              slotMinYs.indices.contains(anchor.pageIndex),
              slotHeights.indices.contains(anchor.pageIndex) else { return }
        let pageTop = slotMinYs[anchor.pageIndex]
        let pageHeight = slotHeights[anchor.pageIndex]
        let targetY = pageTop + pageHeight * anchor.intraPageFraction
        let clamped = min(max(0, targetY), maxOffsetY)
        guard abs(clamped - scrollView.contentOffset.y) > 0.5 else { return }
        scrollView.contentOffset = CGPoint(x: 0, y: clamped)
        // 位置变了，窗口与图片绑定要跟着重算，否则会残留旧窗口的图。
        syncMaterializedWindow()
        updateVisibleWindowImages()
        handleScrollPositionChanged()
    }

    private func syncSlotStates(pageStates: [Int: ReaderPageLoadState]) {
        guard pageCount > 0 else { return }
        // 先确保窗口内索引都已绑定真实视图，再按状态签名同步（避免空闲槽位取不到）。
        syncMaterializedWindow()
        let active = ReaderWindowPolicy.imageRetentionRange(
            centerIndex: effectiveVisiblePageIndex,
            count: pageCount
        )
        guard active.isValid else { return }

        for index in active.lower...active.upper {
            guard let slot = slotViewByIndex[index] else { continue }
            let state = pageStates[index] ?? .idle
            let signature = SlotStateSignature(state)
            guard appliedSlotStates[index] != signature else { continue }
            appliedSlotStates[index] = signature

            switch state {
            case .loading, .idle:
                if slot.imageView.image == nil {
                    slot.showLoading()
                }
            case .failed(let message):
                // 显式保持失败文案与重试入口；回收时已清除 applied 状态，滑回会重新应用。
                slot.showError(message)
            case .loaded:
                if slot.imageView.image == nil, activeImageTasks[index] == nil {
                    loadImageIfVisibleOrNearby(index: index)
                }
            }
        }

        if active != lastAppliedWindow {
            updateVisibleWindowImages()
        }
    }

    /// ORCH-02：当前可见页处于失败态时返回其索引，否则 nil。
    /// 只读快照，不做任何加载或状态写入。
    private var visibleFailedPageIndex: Int? {
        let index = effectiveVisiblePageIndex
        guard index >= 0, index < pageCount else { return nil }
        if case .failed = lastKnownPageStates[index] { return index }
        return nil
    }

    /// 跳转 pending 时以跳转目标（0-based index）为中心，否则取滚动探测结果。
    /// ReaderViewModel 侧同样使用 0-based index；页码 +1 只在视图显示时换算。
    private var effectiveVisiblePageIndex: Int {
        if let pending = pendingJumpRequest {
            return ReaderWindowPolicy.visibleIndex(rawIndex: pending.pageIndex, count: pageCount)
        }
        return computeCurrentVisiblePageIndex()
    }

    private func updateVisibleWindowImages() {
        guard pageCount > 0 else { return }
        // 图片窗口由可见中心推进；先让真实视图窗口跟上，再回收/加载图片。
        syncMaterializedWindow()
        let keep = ReaderWindowPolicy.imageRetentionRange(
            centerIndex: effectiveVisiblePageIndex,
            count: pageCount
        )
        guard keep.isValid else { return }
        lastAppliedWindow = keep

        // 回收仍绑定但已滑出保留窗口的图片（余量区视图本身保留，仅清位图）。
        for idx in Array(loadedImageIndices) where !keep.contains(idx) {
            if let slot = slotViewByIndex[idx] {
                slot.clearImageForReuse()
            }
            loadedImageIndices.remove(idx)
            activeImageTasks[idx]?.cancel()
            activeImageTasks[idx] = nil
        }

        for idx in keep.lower...keep.upper {
            if let slot = slotViewByIndex[idx],
               slot.imageView.image == nil,
               activeImageTasks[idx] == nil {
                loadImageIfVisibleOrNearby(index: idx)
            }
        }
    }

    private func loadImageIfVisibleOrNearby(index: Int) {
        guard index >= 0, index < pageCount else { return }
        guard let provider = imageProvider else { return }
        guard ReaderWindowPolicy.shouldPrefetch(
            index: index,
            centerIndex: effectiveVisiblePageIndex,
            count: pageCount
        ) else { return }

        let targetChapter = currentChapterId
        activeImageTasks[index]?.cancel()
        activeImageTasks[index] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await provider(index)
            self.activeImageTasks[index] = nil
            // 滑出窗口后槽位被回收、绑定解除：此时即使图片任务侥幸未取消也不得串页。
            guard !Task.isCancelled,
                  self.currentChapterId == targetChapter,
                  index < self.pageCount,
                  let slot = self.slotViewByIndex[index] else { return }
            guard let result else { return }

            // 防止旧图串页：复用槽先清空旧位图，再装新图。
            slot.clearImageForReuse()
            slot.setLoadedImage(result.image)
            self.loadedImageIndices.insert(index)

            let ratio = result.aspectRatio
            // 比例逐页到达：判定通过后只更新该页数值，不做整章重算。
            let needsApply = ReaderWindowPolicy.shouldApplyMeasuredRatio(
                ratio: ratio,
                previousRatio: self.knownAspectRatios[index],
                alreadyMeasured: self.measuredAspectRatioIndices.contains(index)
            )
            if needsApply {
                self.measuredAspectRatioIndices.insert(index)
                let oldHeight = self.slotHeights[index]
                // 判定必须用【变更前】几何（等价于基线的 `self.slots[index].frame.maxY`：
                // 基线改完约束常量后 Auto Layout 尚未 flush，frame 仍是旧值）。
                // `slotMinYs[index]` 只累加本页之前的高度，本页高度变化不影响它，
                // 所以旧上界可以在这里直接取。若改用新上界，视口上方的页**变高**时
                // 条件会失效、补偿被静默跳过，用户正在读的那一屏整屏下移。
                let oldMaxY = self.slotMinYs[index] + oldHeight
                let newHeight = CGFloat(ReaderWindowPolicy.slotHeight(
                    columnWidth: Double(self.currentColumnWidth),
                    aspectRatio: ratio
                ))
                self.knownAspectRatios[index] = ratio
                self.slotHeights[index] = newHeight
                // 比例逐页到达：只修正该页之后的前缀和后缀，不做整章重算。
                self.updateSlotMinYsSuffix(from: index)
                self.layoutMaterializedSlots()
                self.ratioVersion += 1
                self.appliedRatioVersion = self.ratioVersion
                self.onPageAspectRatio?(index, ratio)

                // Preserve reading position if a slot above the viewport changes height.
                if oldMaxY < self.scrollView.contentOffset.y + 40 {
                    let delta = newHeight - oldHeight
                    let adjustedY = max(0, self.scrollView.contentOffset.y + delta)
                    self.scrollView.contentOffset.y = adjustedY
                }
            }
        }
    }

    private func scrollToPage(index: Int, animated: Bool) {
        guard index >= 0, index < pageCount, slotMinYs.indices.contains(index) else { return }
        layoutMaterializedSlots()
        let targetY = min(max(0, slotMinYs[index]), maxOffsetY)
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        lastReportedPage = index
        syncMaterializedWindow()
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
        guard !slotMinYs.isEmpty else { return 0 }
        let probeY = scrollView.contentOffset.y + scrollView.bounds.height * 0.3
        // slotMaxY[i] == slotMinYs[i+1]；找第一个 i 使 slotMaxY[i] >= probeY。
        // 前缀和单调，二分把滚动热路径从 O(页数) 降到 O(log 页数)。
        var low = 1
        var high = slotMinYs.count
        while low < high {
            let mid = (low + high) / 2
            if slotMinYs[mid] >= probeY {
                high = mid
            } else {
                low = mid + 1
            }
        }
        let contentHeight = scrollView.contentSize.height
        let viewportHeight = scrollView.bounds.height
        let maxOffset = max(0, contentHeight - viewportHeight)
        let isAtBottom = contentHeight > viewportHeight
            && scrollView.contentOffset.y >= maxOffset - 1
        return ReaderWindowPolicy.visibleIndex(
            rawIndex: low - 1,
            count: slotMinYs.count,
            isAtBottom: isAtBottom
        )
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
                    // 放大态下单击没有延迟动作（只等双击退出放大），因此不触发等待提示。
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
                // ORCH-02：当前可见页处于失败态时，单击 = 重试该页（与分页模式的
                // 「重试该页」按钮语义对齐），双击仍为缩放。这样按钮本身无需成为
                // 可聚焦元素，容器焦点链与方向键 / 翻滚 / 缩放行为完全不变。
                if let failedIndex = visibleFailedPageIndex {
                    selectDetector.handleSelectPress(
                        isDoubleOnly: false,
                        commitsTurn: false,
                        onPending: { [weak self] window in
                            self?.onSelectPending?(window)
                        },
                        onSingle: { [weak self] in
                            self?.onRetryPage?(failedIndex)
                        },
                        onDouble: { [weak self] in
                            self?.onToggleZoom?()
                        }
                    )
                    break
                }
                selectDetector.handleSelectPress(
                    isDoubleOnly: false,
                    onPending: { [weak self] window in
                        self?.onSelectPending?(window)
                    },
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
    /// ORCH-02：失败页重试入口。与分页模式的「重试该页」对齐；仅失败态可见。
    private let retryButton = UIButton(type: .system)
    private var pageNumber: Int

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

        // ORCH-02：与分页模式 OnlineReaderView.swift:968/:987 的「重试该页」样式对齐。
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle("重试该页", for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        retryButton.isHidden = true
        // ORCH-02：按钮是**纯视觉提示**，不可聚焦。
        // 原因：若按钮进入焦点链，容器 canBecomeFocused 的既有行为（方向键/翻滚/缩放）
        // 会被打断，且按 select 时焦点在按钮上会绕过容器的双击缩放判定。
        // 实际重试由容器在「可见页失败 + 单击 select」时触发（见 pressesEnded）。
        // 注意：canBecomeFocused 在 UIKit 中是**只读**属性（`var canBecomeFocused: Bool { get }`，
        // UIView.h 里是 `@property(nonatomic, readonly)`），不能赋值，只能子类 override。
        // 这里不必 override：按 Apple 文档，userInteractionEnabled = false 的视图
        // 本来就不会获得焦点（与 isHidden / alpha == 0 同列），只保留下面这一行即可。
        retryButton.isUserInteractionEnabled = false
        addSubview(retryButton)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -14),

            statusLabel.topAnchor.constraint(equalTo: indicator.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            retryButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            retryButton.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 复用绑定：切换页号并重置为干净占位态（清图、停转、显示页码）。
    /// ORCH-02：同时隐藏重试按钮——槽位换页后旧的失败态不再适用。
    func bind(pageNumber: Int) {
        self.pageNumber = pageNumber
        imageView.image = nil
        indicator.stopAnimating()
        statusLabel.text = "第 \(pageNumber) 页"
        statusLabel.isHidden = false
        retryButton.isHidden = true
    }

    func showLoading() {
        statusLabel.text = "第 \(pageNumber) 页"
        statusLabel.isHidden = false
        indicator.startAnimating()
        // ORCH-02：加载中不显示重试，避免用户在请求在途时重复触发。
        retryButton.isHidden = true
    }

    func showError(_ message: String) {
        indicator.stopAnimating()
        statusLabel.text = message
        statusLabel.isHidden = false
        // ORCH-02：失败态是唯一显示重试按钮的状态。
        retryButton.isHidden = false
    }

    func setLoadedImage(_ image: UIImage) {
        imageView.image = image
        indicator.stopAnimating()
        statusLabel.isHidden = true
        // ORCH-02：已加载页不出现重试按钮。
        retryButton.isHidden = true
    }

    func clearImageForReuse() {
        imageView.image = nil
        statusLabel.text = "第 \(pageNumber) 页"
        statusLabel.isHidden = false
        indicator.stopAnimating()
        // ORCH-02：回收为干净占位态，按钮一并隐藏。
        retryButton.isHidden = true
    }
}
#endif
