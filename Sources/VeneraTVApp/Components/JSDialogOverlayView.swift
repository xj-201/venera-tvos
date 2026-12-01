import SwiftUI
import VeneraCore
#if canImport(UIKit)
import UIKit
#endif

/// Presents interactive `UI.showDialog`, `UI.showInputDialog`, and `UI.showSelectDialog`
/// prompts requested by Venera `.js` comic source plugins.
struct JSDialogPromptView: View {
    let prompt: AppDialogPrompt

    var body: some View {
        NavigationStack {
            switch prompt {
            case .messageDialog(_, let title, let content, let actions, let dismiss):
                MessageDialogBody(
                    title: title,
                    content: content,
                    actions: actions,
                    dismiss: dismiss
                )
            case .inputDialog(_, let title, let imageURL, let imageData, let submit):
                InputDialogBody(
                    title: title,
                    imageURL: imageURL,
                    imageData: imageData,
                    submit: submit
                )
            case .selectDialog(_, let title, let options, let initialIndex, let select):
                SelectDialogBody(
                    title: title,
                    options: options,
                    initialIndex: initialIndex,
                    select: select
                )
            }
        }
    }
}

private struct MessageDialogBody: View {
    let title: String
    let content: String
    let actions: [JSDialogAction]
    let dismiss: @Sendable () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(title.isEmpty ? "插件提示" : title)
                .font(.title2.weight(.bold))

            ScrollView {
                Text(content)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)

            HStack(spacing: 20) {
                if actions.isEmpty {
                    Button("确定") {
                        dismiss()
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                } else {
                    ForEach(actions) { action in
                        Button(action.text) {
                            Task {
                                await action.callback()
                                dismiss()
                            }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: action.style == "filled"))
                    }
                }
            }
        }
        .padding(60)
        .onExitCommand {
            dismiss()
        }
        .onDisappear {
            dismiss()
        }
    }
}

private struct InputDialogBody: View {
    let title: String
    let imageURL: String?
    let imageData: Data?
    let submit: @Sendable (String?) async -> String?

    @State private var inputText = ""
    @State private var validationError: String?
    @State private var isSubmitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title.isEmpty ? "输入信息" : title)
                .font(.title2.weight(.bold))

            #if canImport(UIKit)
            if let imageData, let uiImage = UIImage(data: imageData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let imageURL, let url = URL(string: imageURL) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    ProgressView()
                }
                .frame(maxHeight: 160)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            #endif

            TextField("请输入内容（支持 Siri 语音或手机遥控器键盘）", text: $inputText)
                .frame(maxWidth: 720)

            if let validationError, !validationError.isEmpty {
                Text(validationError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 20) {
                Button("取消", role: .cancel) {
                    Task {
                        _ = await submit(nil)
                    }
                }
                .buttonStyle(TVPillButtonStyle())
                .disabled(isSubmitting)

                Button(isSubmitting ? "提交中…" : "确认") {
                    Task {
                        isSubmitting = true
                        let error = await submit(inputText)
                        isSubmitting = false
                        if let error, !error.isEmpty {
                            validationError = error
                        }
                    }
                }
                .buttonStyle(TVPillButtonStyle(isSelected: true))
                .disabled(isSubmitting)
            }
        }
        .padding(60)
        .onExitCommand {
            Task {
                _ = await submit(nil)
            }
        }
        .onDisappear {
            Task {
                _ = await submit(nil)
            }
        }
    }
}

private struct SelectDialogBody: View {
    let title: String
    let options: [String]
    let initialIndex: Int?
    let select: @Sendable (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title.isEmpty ? "请选择" : title)
                .font(.title2.weight(.bold))

            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        Button {
                            select(index)
                        } label: {
                            HStack {
                                Text(option)
                                    .font(.body)
                                Spacer()
                                if initialIndex == index {
                                    Image(systemName: "checkmark.circle.fill")
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                        }
                        .buttonStyle(TVSurfaceCardButtonStyle(isSelected: initialIndex == index))
                    }
                }
            }
            .frame(maxHeight: 460)

            Button("取消", role: .cancel) {
                select(nil)
            }
            .buttonStyle(TVPillButtonStyle())
        }
        .padding(60)
        .onExitCommand {
            select(nil)
        }
        .onDisappear {
            select(nil)
        }
    }
}
