import SwiftUI
import VeneraCore

/// Focusable tvOS poster card for comics across Discover, Search, Bookshelf, and History.
struct ComicCardView<MenuContent: View>: View {
    let comic: Comic
    let imageCache: ImageCacheService
    var badgeText: String? = nil
    var width: CGFloat = 236
    var onSelect: () -> Void
    @ViewBuilder var menuContent: () -> MenuContent

    @Environment(\.isFocused) private var isFocused

    private var posterHeight: CGFloat {
        width * 1.42
    }

    private var displayedTags: [String] {
        comic.tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { $0 }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    AsyncCachedImage(
                        url: comic.cover,
                        sourceKey: comic.sourceKey,
                        comicId: comic.id,
                        imageCache: imageCache,
                        maxPixelSize: 640
                    )
                    .frame(width: width, height: posterHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    HStack(alignment: .top, spacing: 8) {
                        if let metric = comic.preferredEngagementMetric {
                            HStack(spacing: 4) {
                                Image(systemName: metric.isLikes ? "heart.fill" : "bookmark.fill")
                                    .font(.caption2)
                                    .foregroundStyle(metric.isLikes ? .pink : .orange)
                                Text(Comic.formatCompactCount(metric.count))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                        }

                        Spacer(minLength: 0)

                        if let stars = comic.stars, stars > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                                Text(String(format: "%.1f", stars))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                        }
                    }
                    .frame(width: width)
                    .padding(10)

                    if let badgeText, !badgeText.isEmpty {
                        VStack {
                            Spacer()
                            HStack {
                                Text(badgeText)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.76), in: Capsule())
                                Spacer()
                            }
                            .padding(10)
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isFocused ? Color.white : Color.white.opacity(0.14),
                            lineWidth: isFocused ? 4 : 1
                        )
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(comic.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let subtitle = comic.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if !comic.description.isEmpty {
                        Text(comic.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if !displayedTags.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(displayedTags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(TVPosterCardButtonStyle())
        .contextMenu {
            menuContent()
        }
    }
}

extension ComicCardView where MenuContent == EmptyView {
    init(
        comic: Comic,
        imageCache: ImageCacheService,
        badgeText: String? = nil,
        width: CGFloat = 236,
        onSelect: @escaping () -> Void
    ) {
        self.comic = comic
        self.imageCache = imageCache
        self.badgeText = badgeText
        self.width = width
        self.onSelect = onSelect
        self.menuContent = { EmptyView() }
    }
}
