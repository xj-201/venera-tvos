import SwiftUI
import VeneraCore

/// Navigation routes inside the Settings tab.
enum SettingsRoute: Hashable {
    case sourceManagement
    case sourceDetail(sourceKey: String)
}

/// Tab 5: Settings screen for source management, LAN QR companion, reading defaults,
/// and online image cache limits/clearing.
/// Intentionally omits proxy/DNS settings, WebDAV sync, and offline downloads.
struct SettingsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel

    @State private var navPath: [SettingsRoute] = []
    @State private var isClearCacheAlertPresented = false

    private let cachePresetsMB = [256, 512, 1024, 2048]

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 36) {
                    if let status = viewModel.statusMessage, !status.isEmpty {
                        bannerView(message: status, tint: .green, systemImage: "checkmark.circle.fill")
                    }
                    if let error = viewModel.errorMessage, !error.isEmpty {
                        bannerView(message: error, tint: .orange, systemImage: "exclamationmark.triangle.fill")
                    }

                    sourcesAndCompanionSection
                    readingDefaultsSection
                    cacheManagementSection
                    aboutSection
                }
                .padding(.vertical, TVLayout.verticalPadding)
                .padding(.horizontal, TVLayout.horizontalPadding)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .sourceManagement:
                    SourceManagementView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onOpenSourceDetail: { key in
                            navPath.append(.sourceDetail(sourceKey: key))
                        }
                    )
                case .sourceDetail(let sourceKey):
                    if let source = viewModel.sources.first(where: { $0.key == sourceKey }) {
                        SourceDetailSettingsView(
                            appViewModel: appViewModel,
                            viewModel: viewModel,
                            source: source
                        )
                    } else {
                        TVEmptyStateView(
                            systemImage: "puzzlepiece.extension",
                            title: "漫画源不存在",
                            message: "该漫画源可能已被移除。"
                        )
                    }
                }
            }
            .task {
                await viewModel.refreshCacheUsage()
            }
            .alert("确认清理在线图片缓存？", isPresented: $isClearCacheAlertPresented) {
                Button("取消", role: .cancel) {}
                Button("清理", role: .destructive) {
                    Task { await viewModel.clearImageCache() }
                }
            } message: {
                Text("将清空内存中及 Caches 目录的临时图片缓存，不影响漫画源与阅读历史。")
            }
        }
    }

    private var sourcesAndCompanionSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("漫画源与局域网助手")
                .font(.title3.weight(.bold))

            HStack(spacing: 24) {
                Button {
                    navPath.append(.sourceManagement)
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("漫画源管理")
                                .font(.headline)
                            let enabledCount = viewModel.sources.filter(\.isEnabled).count
                            Text("已安装 \(viewModel.sources.count) 个源 · 已启用 \(enabledCount) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(24)
                }
                .buttonStyle(TVSurfaceCardButtonStyle())

                Button {
                    Task { await appViewModel.presentLANCompanion() }
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("局域网扫码助手")
                                .font(.headline)
                            Text("手机扫码导入 Cookie/Session 或上传 .js 漫画源")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(24)
                }
                .buttonStyle(TVSurfaceCardButtonStyle())
            }
        }
        .focusSection()
    }

    private var readingDefaultsSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("阅读默认设置")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 14) {
                Text("默认阅读模式")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(ReadingMode.allCases, id: \.self) { mode in
                            Button(mode.displayName) {
                                viewModel.setDefaultReadingMode(mode)
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: viewModel.defaultReadingMode == mode))
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("触控板滑动 / 滚动方向")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    ForEach(ScrollDirectionMode.allCases, id: \.self) { direction in
                        Button(direction.displayName) {
                            viewModel.setScrollDirection(direction)
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.scrollDirection == direction, tint: .indigo))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    Text("条漫默认图片宽度（30%–100%）：\(Int((viewModel.webtoonWidthRatio * 100).rounded()))%")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    Button("-5%") {
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio - 0.05)
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .disabled(viewModel.webtoonWidthRatio <= 0.301)

                    Button("+5%") {
                        viewModel.setWebtoonWidthRatio(viewModel.webtoonWidthRatio + 0.05)
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .orange))
                    .disabled(viewModel.webtoonWidthRatio >= 0.999)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(WebtoonWidthPreset.allCases, id: \.self) { preset in
                            let selected = abs(viewModel.webtoonWidthRatio - preset.rawValue) < 0.025
                            Button(preset.displayName) {
                                viewModel.setWebtoonWidthRatio(preset.rawValue)
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selected, tint: .orange))
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("遥控器圆环时间线微调")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    Button {
                        viewModel.setJogWheelEnabled(!viewModel.isJogWheelEnabled)
                    } label: {
                        Label(
                            viewModel.isJogWheelEnabled ? "已开启：沿圆环顺/逆时针画圈微调跳转" : "已关闭圆环手势",
                            systemImage: viewModel.isJogWheelEnabled ? "dial.medium.fill" : "dial.medium"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: viewModel.isJogWheelEnabled, tint: .mint))
                }
            }
        }
        .focusSection()
    }

    private var cacheManagementSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("在线图片缓存")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前缓存占用：\(viewModel.formattedCacheUsage)")
                            .font(.headline)
                        Text("缓存上限：\(viewModel.maxCacheSizeMB) MB（仅用于在线阅读加速，不保存离线下载）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        Task { await viewModel.refreshCacheUsage() }
                    } label: {
                        Label("刷新统计", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(TVPillButtonStyle())

                    Button(role: .destructive) {
                        isClearCacheAlertPresented = true
                    } label: {
                        Label("清除图片缓存", systemImage: "trash")
                    }
                    .buttonStyle(TVPillButtonStyle(tint: .red))
                }

                HStack(spacing: 16) {
                    Text("磁盘上限：")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    ForEach(cachePresetsMB, id: \.self) { mb in
                        Button("\(mb) MB") {
                            Task { await viewModel.setMaxCacheSizeMB(mb) }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.maxCacheSizeMB == mb))
                    }
                }
            }
            .padding(28)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
        .focusSection()
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关于 Venera tvOS")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 8) {
                Text("Venera tvOS 纯在线漫画阅读器")
                    .font(.headline)
                Text("原生复用 Venera .js 漫画源与 assets/init.js 运行时；专注大屏在线浏览、聚合搜索、源内账号书架、评论互动与 4K 在线阅读。网络请求使用系统路由网络。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func bannerView(message: String, tint: Color, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.callout)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
    }
}
