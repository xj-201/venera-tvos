import SwiftUI

// MARK: - V 路径（相对合成图标图的归一化坐标，取自外圈与内圈两笔之间间隙的正中线，
// 与两侧笔画等距；底部两条中线在中央交汇）

/// 非主线程隔离的纯几何数据，供 `Shape.path(in:)` 调用（`Shape` 的 `path(in:)` 非 isolated）。
private enum SplashGeometry {
    static let vStart = CGPoint(x: 0.3669, y: 0.2708)
    static let vVertex = CGPoint(x: 0.5, y: 0.7271)
    static let vEnd = CGPoint(x: 0.6331, y: 0.2708)

    /// 光点直径占图标宽度的比例：间隙宽约 28px / 图标 800px，
    /// 直径取 0.035 时光点恰好同时接触外圈与内圈两笔。
    static let dotDiameterFraction: CGFloat = 0.035

    /// 光点中心：前半程 起点→底部顶点，后半程 顶点→右上终点（两段等长，匀速）。
    static func vDotPoint(progress: CGFloat, size: CGSize) -> CGPoint {
        let a = CGPoint(x: vStart.x * size.width, y: vStart.y * size.height)
        let m = CGPoint(x: vVertex.x * size.width, y: vVertex.y * size.height)
        let b = CGPoint(x: vEnd.x * size.width, y: vEnd.y * size.height)
        let t = Double(progress)
        if t < 0.5 {
            let k = t / 0.5
            return CGPoint(x: a.x + (m.x - a.x) * k, y: a.y + (m.y - a.y) * k)
        }
        let k = (t - 0.5) / 0.5
        return CGPoint(x: m.x + (b.x - m.x) * k, y: m.y + (b.y - m.y) * k)
    }
}

/// 启动页：放大版 App 图标居中展示，一枚光点沿图标中的 V 字母跑动；
/// 光点跑完（3 秒）后淡出启动页，交还主界面（默认选中「推荐」页签）。
///
/// V 路径取自图标前景层（800x480）外圈与内圈两笔之间间隙的正中线：
/// 光点在两笔正中滑行，直径恰好同时接触内外两笔；两段等长，
/// 前半程沿左侧中线滑向底部中央、后半程沿右侧中线滑回右上。
struct SplashView: View {
    var onFinish: () -> Void

    // MARK: - 时长配置

    /// 光点沿 V 跑完的用时（秒）
    private let dotRunDuration: Double = 3.0
    /// 跑完后的淡出时长（秒）
    private let fadeOutDuration: Double = 0.3

    @State private var dotProgress: CGFloat = 0
    @State private var isFadingOut = false
    @State private var iconAppeared = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            iconWithDot
        }
        .opacity(isFadingOut ? 0 : 1)
        .task {
            await runSplashSequence()
        }
    }

    // MARK: - 图标与光点

    private var iconWithDot: some View {
        Image("SplashAppIcon")
            .resizable()
            .scaledToFit()
            .frame(width: 520, height: 312)
            .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 30, y: 16)
            .scaleEffect(iconAppeared ? 1 : 0.94)
            .opacity(iconAppeared ? 1 : 0)
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        // 光点已跑过部分的微光轨迹
                        // 注意：trim 是 Shape 方法，必须在 stroke 之前调用
                        vPath(in: size)
                            .trim(from: 0, to: dotProgress)
                            .stroke(
                                Color.white.opacity(0.55),
                                style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)
                            )
                            .blur(radius: 6)

                        // 光点本体：Shape 的 animatableData 逐帧插值 progress 并重绘位置，
                        // 保证轨迹是 V 形（.position 的隐式动画只会做起点→终点的直线插值）
                        VDotShape(progress: dotProgress)
                            .fill(Color.white)
                            .shadow(color: .cyan.opacity(0.9), radius: 12)
                            .shadow(color: .white, radius: 5)
                    }
                }
            }
    }

    private func vPath(in size: CGSize) -> Path {
        Path { path in
            path.move(to: scaledPoint(SplashGeometry.vStart, in: size))
            path.addLine(to: scaledPoint(SplashGeometry.vVertex, in: size))
            path.addLine(to: scaledPoint(SplashGeometry.vEnd, in: size))
        }
    }

    private func scaledPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    // MARK: - 时序

    @MainActor
    private func runSplashSequence() async {
        // 图标入场
        withAnimation(.easeOut(duration: 0.45)) {
            iconAppeared = true
        }
        try? await Task.sleep(nanoseconds: 150_000_000)

        // 光点沿 V 跑动（3 秒）
        withAnimation(.easeInOut(duration: dotRunDuration)) {
            dotProgress = 1
        }
        try? await Task.sleep(nanoseconds: UInt64(dotRunDuration * 1_000_000_000))

        // 跑完后淡出，交还主界面（推荐页）
        withAnimation(.easeIn(duration: fadeOutDuration)) {
            isFadingOut = true
        }
        try? await Task.sleep(nanoseconds: UInt64(fadeOutDuration * 1_000_000_000))
        onFinish()
    }
}

/// 光点：progress 作为 animatableData，SwiftUI 每帧按插值后的 progress
/// 在 V 路径对应位置重绘圆点，实现沿间隙中线的 V 形轨迹；
/// 直径按图标宽度比例缩放，恰好同时接触内外两笔。
private struct VDotShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = SplashGeometry.vDotPoint(progress: progress, size: rect.size)
        let radius = rect.width * SplashGeometry.dotDiameterFraction / 2
        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        return path
    }
}
