import SwiftUI
import VeneraCore
#if canImport(UIKit)
import UIKit
#endif

/// Modal view displaying the LAN QR Companion Server (`NWListener` + `CIQRCodeGenerator`):
/// mobile browsers scan the QR code to submit Cookie/Session/localStorage or upload `.js` comic sources.
struct LANCompanionView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SettingsViewModel

    @State private var selectedTargetSourceKey: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 56) {
                    qrCodePanel
                    instructionsPanel
                }
                .padding(60)
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                selectedTargetSourceKey = viewModel.lanSession?.targetSourceKey
            }
            .onChange(of: viewModel.lanSession?.targetSourceKey) { _, newKey in
                selectedTargetSourceKey = newKey
            }
            .onExitCommand {
                Task { await appViewModel.dismissLANCompanion() }
            }
        }
    }

    private var qrCodePanel: some View {
        VStack(spacing: 24) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 400, height: 400)

                if viewModel.isLANServerStarting {
                    ProgressView("正在启动局域网服务…")
                        .tint(.black)
                } else {
                    qrCodeImageView
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)

            if let session = viewModel.lanSession {
                VStack(spacing: 8) {
                    Text(session.urlString)
                        .font(.callout.monospaced())
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Text("一次性安全令牌：\(session.token)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var qrCodeImageView: some View {
        #if canImport(UIKit)
        if let pngData = viewModel.lanQRCodePNG, let uiImage = UIImage(data: pngData) {
            Image(uiImage: uiImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 340, height: 340)
        } else {
            placeholderQR
        }
        #else
        placeholderQR
        #endif
    }

    private var placeholderQR: some View {
        VStack(spacing: 12) {
            Image(systemName: "qrcode")
                .font(.system(size: 72))
                .foregroundStyle(.black.opacity(0.6))
            Text("未能生成二维码")
                .font(.callout)
                .foregroundStyle(.black.opacity(0.7))
        }
    }

    private var instructionsPanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text("手机浏览器扫码协同")
                    .font(.title2.weight(.bold))
                Text("确保手机与 Apple TV 处于同一局域网（Wi-Fi），使用手机相机扫描左侧二维码即可打开配置网页：")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("导入网页登录 Cookie / JSON / localStorage（用于替代 WebView 登录）", systemImage: "person.badge.key.fill")
                Label("直接向 Apple TV 上传 Venera .js 漫画源插件文件", systemImage: "doc.badge.plus")
            }
            .font(.callout)

            if !viewModel.sources.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("预设目标漫画源（可选）")
                        .font(.headline)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            Button("通用 / 上传 .js") {
                                selectedTargetSourceKey = nil
                                Task { await viewModel.startLANCompanion(targetSourceKey: nil) }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selectedTargetSourceKey == nil))

                            ForEach(viewModel.sources) { source in
                                Button(source.name) {
                                    selectedTargetSourceKey = source.key
                                    Task { await viewModel.startLANCompanion(targetSourceKey: source.key) }
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selectedTargetSourceKey == source.key))
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                .focusSection()
            }

            statusBox

            HStack(spacing: 18) {
                Button {
                    Task {
                        await viewModel.startLANCompanion(targetSourceKey: selectedTargetSourceKey)
                    }
                } label: {
                    Label("刷新地址与令牌", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVPillButtonStyle())

                Button("完成并关闭") {
                    Task {
                        await appViewModel.dismissLANCompanion()
                    }
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusBox: some View {
        let eventText = viewModel.lanEventMessage ?? viewModel.lanSession?.lastEventMessage
        return VStack(alignment: .leading, spacing: 8) {
            Text("实时接收状态")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let eventText, !eventText.isEmpty {
                Label(eventText, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Label(
                    viewModel.lanSession?.isRunning == true ? "服务监听中，等待手机端提交数据…" : "服务尚未启动",
                    systemImage: "dot.radiowaves.left.and.right"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}
