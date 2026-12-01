import SwiftUI
import VeneraCore

/// Paginated comments and nested reply sheet for comic details and chapters.
struct CommentsView: View {
    let appViewModel: AppViewModel
    let comic: ComicDetails

    @State private var viewModel: CommentsViewModel
    @State private var selectedReplyTarget: Comment?

    init(
        appViewModel: AppViewModel,
        comic: ComicDetails,
        replyToComment: Comment? = nil,
        episodeId: String? = nil
    ) {
        self.appViewModel = appViewModel
        self.comic = comic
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
            .navigationTitle(viewModel.replyToComment == nil ? (viewModel.episodeId == nil ? "作品评论" : "章节评论") : "评论回复")
            .task {
                await viewModel.loadInitial()
            }
            .sheet(item: $selectedReplyTarget) { target in
                CommentsView(
                    appViewModel: appViewModel,
                    comic: comic,
                    replyToComment: target,
                    episodeId: viewModel.episodeId
                )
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
                        commentCard(comment)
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

    private func commentCard(_ comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if let avatar = comment.avatar, !avatar.isEmpty {
                    AsyncCachedImage(
                        url: avatar,
                        sourceKey: viewModel.sourceKey,
                        comicId: nil,
                        imageCache: appViewModel.imageCache,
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

            HStack(spacing: 14) {
                if viewModel.canLikeComment && comment.commentID != nil {
                    Button {
                        Task { await viewModel.toggleLike(comment: comment) }
                    } label: {
                        Label(
                            comment.isLiked == true ? "已赞" : "赞",
                            systemImage: comment.isLiked == true ? "hand.thumbsup.fill" : "hand.thumbsup"
                        )
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: comment.isLiked == true))
                }

                if viewModel.canVoteComment && comment.commentID != nil {
                    Button {
                        Task { await viewModel.vote(comment: comment, isUp: true) }
                    } label: {
                        Label("顶", systemImage: "arrow.up")
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: comment.voteStatus == .upvote))

                    Button {
                        Task { await viewModel.vote(comment: comment, isUp: false) }
                    } label: {
                        Label("踩", systemImage: "arrow.down")
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: comment.voteStatus == .downvote, tint: .orange))
                }

                if comment.canReply {
                    Button {
                        selectedReplyTarget = comment
                    } label: {
                        Label("回复 (\(comment.replyCount ?? 0))", systemImage: "arrowshape.turn.up.left")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
        .focusSection()
    }

    private var composerBar: some View {
        HStack(spacing: 18) {
            TextField("发表评论（支持语音听写 / 手机键盘）", text: $viewModel.draftComment)
                .submitLabel(.send)
                .onSubmit {
                    Task { await viewModel.sendComment() }
                }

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
