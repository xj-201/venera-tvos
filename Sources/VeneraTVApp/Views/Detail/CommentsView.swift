import SwiftUI
import VeneraCore

/// Composer availability/focus snapshot reported by `CommentsView` to its host overlay.
struct CommentComposerState: Equatable {
    let isAvailable: Bool
    let isFocused: Bool

    static let hidden = CommentComposerState(isAvailable: false, isFocused: false)
}

/// One-shot token requesting focus on the comment composer.
struct CommentComposerFocusRequest: Equatable {
    let id = UUID()
}

/// Paginated comments and nested reply sheet for comic details and chapters.
struct CommentsView: View {
    let appViewModel: AppViewModel
    let comic: ComicDetails
    private let handlesExitAndPlayPauseCommands: Bool
    private let focusComposerRequest: CommentComposerFocusRequest?
    private let onComposerStateChange: ((CommentComposerState) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: CommentsViewModel
    @State private var selectedReplyTarget: Comment?
    @FocusState private var isComposerFocused: Bool

    init(
        appViewModel: AppViewModel,
        comic: ComicDetails,
        replyToComment: Comment? = nil,
        episodeId: String? = nil,
        handlesExitAndPlayPauseCommands: Bool = true,
        focusComposerRequest: CommentComposerFocusRequest? = nil,
        onComposerStateChange: ((CommentComposerState) -> Void)? = nil
    ) {
        self.appViewModel = appViewModel
        self.comic = comic
        self.handlesExitAndPlayPauseCommands = handlesExitAndPlayPauseCommands
        self.focusComposerRequest = focusComposerRequest
        self.onComposerStateChange = onComposerStateChange
        _viewModel = State(
            initialValue: appViewModel.makeCommentsViewModel(
                comic: comic,
                replyToComment: replyToComment,
                episodeId: episodeId
            )
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let parent = viewModel.replyToComment {
                    parentCommentBanner(parent)
                }

                commentsBody

                if viewModel.canSendComment {
                    composerBar
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onExitCommand(if: handlesExitAndPlayPauseCommands) {
                dismiss()
            }
            .onPlayPauseCommand(if: handlesExitAndPlayPauseCommands) {
                focusComposerIfNeeded()
            }
            .task {
                await viewModel.loadInitial()
            }
            .onAppear {
                onComposerStateChange?(
                    CommentComposerState(
                        isAvailable: viewModel.canSendComment,
                        isFocused: isComposerFocused
                    )
                )
            }
            .onChange(of: focusComposerRequest) { _, _ in
                guard viewModel.canSendComment else { return }
                requestComposerFocus()
            }
            .onChange(of: isComposerFocused) { _, focused in
                onComposerStateChange?(
                    CommentComposerState(
                        isAvailable: viewModel.canSendComment,
                        isFocused: focused
                    )
                )
            }
            .onChange(of: viewModel.canSendComment) { _, available in
                onComposerStateChange?(
                    CommentComposerState(
                        isAvailable: available,
                        isFocused: available ? isComposerFocused : false
                    )
                )
            }
            .fullScreenCover(item: $selectedReplyTarget) { target in
                CommentsView(
                    appViewModel: appViewModel,
                    comic: comic,
                    replyToComment: target,
                    episodeId: viewModel.episodeId
                )
                .tvModalBackdrop()
            }
            .alert(
                "评论操作提示",
                isPresented: Binding(
                    get: { viewModel.actionErrorMessage != nil },
                    set: { if !$0 { viewModel.actionErrorMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) {
                    viewModel.actionErrorMessage = nil
                }
            } message: {
                Text(viewModel.actionErrorMessage ?? "")
            }
        }
    }

    /// 评论界面的 Play/Pause 键：评论可用时，单击一次即可把焦点移到评论输入框。
    private func focusComposerIfNeeded() {
        guard viewModel.canSendComment, !isComposerFocused else { return }
        requestComposerFocus()
    }

    private func requestComposerFocus() {
        DispatchQueue.main.async {
            isComposerFocused = true
        }
    }

    private func parentCommentBanner(_ parent: Comment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(parent.userName)
                    .font(.headline)
                Spacer()
                if let time = parent.time {
                    Text(time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(parent.content)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08))
    }

    @ViewBuilder
    private var commentsBody: some View {
        if viewModel.isLoading && viewModel.comments.isEmpty {
            ProgressView("正在加载评论…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = viewModel.errorMessage, viewModel.comments.isEmpty {
            TVErrorRetryView(message: error) {
                Task { await viewModel.loadInitial() }
            }
        } else if viewModel.comments.isEmpty {
            TVEmptyStateView(
                systemImage: "bubble.left.and.bubble.right",
                title: "暂无评论",
                message: viewModel.canSendComment ? "欢迎发表第一条评论。" : "该作品评论区暂时为空。"
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(viewModel.comments) { comment in
                        CommentRowCardView(
                            comment: comment,
                            sourceKey: viewModel.sourceKey,
                            imageCache: appViewModel.imageCache,
                            canLikeComment: viewModel.canLikeComment,
                            canVoteComment: viewModel.canVoteComment,
                            onToggleLike: {
                                Task { await viewModel.toggleLike(comment: comment) }
                            },
                            onVote: { isUp in
                                Task { await viewModel.vote(comment: comment, isUp: isUp) }
                            },
                            onReply: {
                                selectedReplyTarget = comment
                            }
                        )
                        .onAppear {
                            if comment.id == viewModel.comments.last?.id, viewModel.hasMorePages {
                                Task { await viewModel.loadMore() }
                            }
                        }
                    }

                    if viewModel.hasMorePages {
                        HStack {
                            Spacer()
                            Button {
                                Task { await viewModel.loadMore() }
                            } label: {
                                if viewModel.isLoadingMore {
                                    ProgressView()
                                } else {
                                    Text("加载更多评论")
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .disabled(viewModel.isLoadingMore)
                            Spacer()
                        }
                        .padding(.vertical, 16)
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 28)
            }
        }
    }

    private var composerBar: some View {
        HStack(spacing: 18) {
            TextField("发表评论（支持语音听写 / 手机键盘）", text: $viewModel.draftComment)
                .focused($isComposerFocused)
                // 键盘上的完成键只结束输入，提交统一由右侧“发送”按钮触发。
                .submitLabel(.done)

            Button(viewModel.isSending ? "发送中…" : "发送") {
                Task { await viewModel.sendComment() }
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
            .disabled(
                viewModel.isSending ||
                viewModel.draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .padding(.vertical, 20)
        .background(.black.opacity(0.45))
        .focusSection()
    }
}

private extension View {
    @ViewBuilder
    func onExitCommand(if enabled: Bool, perform action: @escaping () -> Void) -> some View {
        if enabled {
            self.onExitCommand(perform: action)
        } else {
            self
        }
    }

    @ViewBuilder
    func onPlayPauseCommand(if enabled: Bool, perform action: @escaping () -> Void) -> some View {
        if enabled {
            self.onPlayPauseCommand(perform: action)
        } else {
            self
        }
    }
}

/// Renders a single comment row on tvOS.
/// When a source (such as JM) exposes no per-comment action buttons, wraps the row in a focusable
/// card button so Siri Remote Up/Down always scrolls smoothly through every comment.
private struct CommentRowCardView: View {
    let comment: Comment
    let sourceKey: String
    let imageCache: ImageCacheService
    let canLikeComment: Bool
    let canVoteComment: Bool
    let onToggleLike: () -> Void
    let onVote: (Bool) -> Void
    let onReply: () -> Void

    private var hasInlineActions: Bool {
        (canLikeComment && comment.commentID != nil) ||
        (canVoteComment && comment.commentID != nil) ||
        comment.canReply
    }

    var body: some View {
        if hasInlineActions {
            VStack(alignment: .leading, spacing: 14) {
                cardContent
                actionRow
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .focusSection()
        } else {
            Button(action: {}) {
                cardContent
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(TVCommentCardButtonStyle())
            .focusSection()
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if let avatar = comment.avatar, !avatar.isEmpty {
                    AsyncCachedImage(
                        url: avatar,
                        sourceKey: sourceKey,
                        comicId: nil,
                        imageCache: imageCache,
                        maxPixelSize: 160
                    )
                    .frame(width: 48, height: 48)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(comment.userName)
                        .font(.headline)
                    if let time = comment.time, !time.isEmpty {
                        Text(time)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let score = comment.score {
                    Text("热度 \(score)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(comment.content)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 14) {
            if canLikeComment && comment.commentID != nil {
                Button(action: onToggleLike) {
                    Label(
                        comment.isLiked == true ? "已赞" : "赞",
                        systemImage: comment.isLiked == true ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                }
                .buttonStyle(TVPillButtonStyle(isSelected: comment.isLiked == true))
            }

            if canVoteComment && comment.commentID != nil {
                Button {
                    onVote(true)
                } label: {
                    Label("顶", systemImage: "arrow.up")
                }
                .buttonStyle(TVPillButtonStyle(isSelected: comment.voteStatus == .upvote))

                Button {
                    onVote(false)
                } label: {
                    Label("踩", systemImage: "arrow.down")
                }
                .buttonStyle(TVPillButtonStyle(isSelected: comment.voteStatus == .downvote, tint: .orange))
            }

            if comment.canReply {
                Button(action: onReply) {
                    Label("回复 (\(comment.replyCount ?? 0))", systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(TVPillButtonStyle())
            }
        }
    }
}

private struct TVCommentCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(isFocused ? 0.14 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white : Color.white.opacity(0.10),
                        lineWidth: isFocused ? 3 : 1
                    )
            )
            .scaleEffect(isFocused ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.16), value: isFocused)
    }
}
