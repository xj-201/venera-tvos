import SwiftUI
import VeneraCore

/// 左侧导航侧栏的全局协调器（替代旧的顶部 TabBar 导航器）。
///
/// 设计约束：
/// - 侧栏是**覆盖层**，不改变内容宽度，`TVLayout.usableContentWidth` 仍为 1644。
/// - 默认完全隐藏，只能通过遥控器 Menu / 返回键唤出，**没有悬浮胶囊**。
/// - 选择标签只切换 `AppViewModel.selectedTab`，保留各标签既有导航栈状态
///   （与旧顶部 TabBar 行为一致）。
@MainActor
@Observable
final class TVSidebarNavigator {
    /// 侧栏是否展开。
    private(set) var isPresented: Bool = false

    /// 打开前置校验（由根视图注入）：存在全局覆盖层（LAN 助手、JS 对话框、
    /// 错误弹窗、阅读器）时禁止唤出侧栏。
    var canPresent: (() -> Bool)?

    /// 打开侧栏。重复调用或存在阻断覆盖层时不生效。
    func present() {
        guard canPresent?() ?? true else { return }
        guard !isPresented else { return }
        isPresented = true
    }

    /// 关闭侧栏（不切换标签）。
    func dismiss() {
        isPresented = false
    }

    /// 选择标签：切换选中标签并关闭侧栏。
    func select(_ tab: AppTab, in appViewModel: AppViewModel) {
        appViewModel.selectedTab = tab
        isPresented = false
    }
}
