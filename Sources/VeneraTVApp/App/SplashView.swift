import SwiftUI

/// 启动页：放大版 App 图标居中展示，一枚光点沿图标中的 V 字母笔画跑动；
/// 光点跑完（3 秒）后淡出启动页，交还主界面（默认选中「推荐」页签）。
///
/// V 路径坐标取自图标前景层（800x480）内圈 V 笔画的中心线：
/// 两段笔画等长，光点前半程滑向底部顶点、后半程滑回右上，全程贴合白色笔画。
struct SplashView: View {
    var onFinish: () -> Void

    // MARK: - 时长配置

    /// 光点沿 V 跑完的用时（秒）
    private let dotRunDuration: Double = 3.0
    /// 跑完后的淡出时长（秒）
    private let fadeOutDuration: Double = 0.3

    // MARK: - V 路径（相对合成图标图的归一化坐标）

    private let vStart = CGPoint(x: 0.4013, y: 0.2708)
    private let vVertex = CGPoint(x: 0.5, y: 0.6167)
    private let vEnd = CGPoint(x: 0.5975, y: 0.2708)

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

                        // 光点本体
                        Circle()
                            .fill(Color.white)
                            .frame(width: 16, height: 16)
                            .shadow(color: .cyan.opacity(0.9), radius: 12)
                            .shadow(color: .white, radius: 5)
                            .position(dotPosition(in: size))
                    }
                }
            }
    }

    private func vPath(in size: CGSize) -> Path {
        Path { path in
            path.move(to: scaledPoint(vStart, in: size))
            path.addLine(to: scaledPoint(vVertex, in: size))
            path.addLine(to: scaledPoint(vEnd, in: size))
        }
    }

    private func scaledPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    /// 光点位置：前半程 起点→底部顶点，后半程 顶点→右上终点（两段等长，匀速）。
    private func dotPosition(in size: CGSize) -> CGPoint {
        let a = scaledPoint(vStart, in: size)
        let m = scaledPoint(vVertex, in: size)
        let b = scaledPoint(vEnd, in: size)
        let t = Double(dotProgress)
        if t < 0.5 {
            let k = t / 0.5
            return CGPoint(x: a.x + (m.x - a.x) * k, y: a.y + (m.y - a.y) * k)
        }
        let k = (t - 0.5) / 0.5
        return CGPoint(x: m.x + (b.x - m.x) * k, y: m.y + (b.y - m.y) * k)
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
