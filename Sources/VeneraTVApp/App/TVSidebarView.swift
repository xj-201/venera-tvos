import SwiftUI
import VeneraCore

extension Color {
    /// 侧栏与页名胶囊的统一强调色（设计稿 #6EA8FF）。
    /// 项目未定义 AccentColor 资产，`Color.accentColor` 会回退成系统蓝，故显式定义。
    static let veneraAccent = Color(red: 110.0 / 255.0, green: 168.0 / 255.0, blue: 255.0 / 255.0)
}

/// 左侧导航侧栏的元数据（标题 / 图标），供侧栏复用。
enum TVSidebarTab {
    static func title(for tab: AppTab) -> String {
        switch tab {
        case .discover: return "推荐"
        case .search: return "聚合搜索"
        case .bookshelf: return "书架"
        case .history: return "历史"
        case .settings: return "设置"
        }
    }

    static func systemImage(for tab: AppTab) -> String {
        switch tab {
        case .discover: return "sparkles"
        case .search: return "magnifyingglass"
        case .bookshelf: return "books.vertical"
        case .history: return "clock"
        case .settings: return "gearshape"
        }
    }
}

/// 左侧唤出侧栏面板：宽 520、贴左满高、右侧两角 32、ultraThinMaterial + 深色叠加。
/// 顶部品牌区，中部 5 个标签行，底部“返回键 关闭”。
struct TVSidebarPanel: View {
    @Bindable var appViewModel: AppViewModel
    @Environment(TVSidebarNavigator.self) private var navigator: TVSidebarNavigator?
    @Namespace private var scope
    @FocusState private var focusedTab: AppTab?

    private let rowHeight: CGFloat = 88
    private let rowSpacing: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Venera")
                    .font(.title.weight(.bold))
                Text("导航")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.top, 56)
            .padding(.bottom, 28)

            VStack(spacing: rowSpacing) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    sidebarRow(for: tab)
                }
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Text("返回键")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )
                Text("关闭")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        }
        .frame(width: 520)
        .frame(maxHeight: .infinity)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 32,
                topTrailingRadius: 32,
                style: .continuous
            )
            .fill(.ultraThinMaterial)
            .overlay {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 32,
                    topTrailingRadius: 32,
                    style: .continuous
                )
                .fill(Color.black.opacity(0.55))
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1)
        }
        .focusSection()
        .focusScope(scope)
        .defaultFocus($focusedTab, appViewModel.selectedTab)
        .onExitCommand {
            navigator?.dismiss()
        }
        .onAppear {
            focusedTab = appViewModel.selectedTab
        }
    }

    private func sidebarRow(for tab: AppTab) -> some View {
        let isSelected = appViewModel.selectedTab == tab
        return Button {
            navigator?.select(tab, in: appViewModel)
        } label: {
            HStack(spacing: 18) {
                Image(systemName: TVSidebarTab.systemImage(for: tab))
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 32, height: 32)
                Text(TVSidebarTab.title(for: tab))
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.headline.weight(.bold))
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: rowHeight)
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.veneraAccent)
                        .frame(width: 4, height: 40)
                        .padding(.leading, 4)
                }
            }
        }
        .buttonStyle(TVSidebarRowButtonStyle(isSelected: isSelected))
        .focused($focusedTab, equals: tab)
        .prefersDefaultFocus(isSelected, in: scope)
    }
}

/// 侧栏行样式：rest 半透明；选中 accentSoft + accent 文字/图标 + 勾；focus 近白底 + 深色内容。
struct TVSidebarRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foregroundColor)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .focusEffectDisabled()
            .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isFocused)
    }

    private var foregroundColor: Color {
        if isFocused { return .black }
        return isSelected ? Color.veneraAccent : .white
    }

    private var backgroundColor: Color {
        if isFocused { return .white }
        return isSelected ? Color.veneraAccent.opacity(0.18) : Color.white.opacity(0.06)
    }

    private var borderColor: Color {
        if isFocused { return .clear }
        return isSelected ? Color.veneraAccent.opacity(0.65) : .clear
    }

    private var borderWidth: CGFloat {
        isSelected && !isFocused ? 1.5 : 0
    }
}
