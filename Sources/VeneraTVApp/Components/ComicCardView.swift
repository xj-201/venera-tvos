import SwiftUI
import VeneraCore

/// Focusable tvOS poster card for comics across Discover, Search, Bookshelf, and History.
struct ComicCardView<MenuContent: View>: View {
    let comic: Comic
    let imageCache: ImageCacheService
    var badgeText: String? = nil
    var showFavoriteBadge: Bool = false
    var showEngagementBadge: Bool = true
    var isFavorited: Bool? = nil
    var width: CGFloat? = nil
    var onSelect: () -> Void
    @ViewBuilder var menuContent: () -> MenuContent

    @Environment(\.isFocused) private var isFocused
    @Environment(\.tvGridCardWidth) private var gridCardWidth: CGFloat?
    @Environment(ComicMetadataEnricher.self) private var metadataEnricher: ComicMetadataEnricher?
    @Environment(SettingsViewModel.self) private var settingsViewModel: SettingsViewModel?
    @Environment(FavoriteStatusStore.self) private var favoriteStatusStore: FavoriteStatusStore?
    @Environment(AppViewModel.self) private var appViewModel: AppViewModel?

    private var displayComic: Comic {
        metadataEnricher?.comic(for: comic) ?? comic
    }

    private var resolvedWidth: CGFloat {
        if let width {
            return width
        }
        if let gridCardWidth {
            return gridCardWidth
        }
        let columns = settingsViewModel?.listColumnsPerRow ?? ComicListDisplayPreferences.defaultColumnsPerRow
        return TVLayout.cardWidth(forColumns: columns)
    }

    private var posterHeight: CGFloat {
        (resolvedWidth / 0.72).rounded()
    }

    private var requestedDisplayFields: [ComicListDisplayField] {
        let fields = settingsViewModel?.listDisplayFields(for: comic.sourceKey)
            ?? appViewModel?.listDisplayFields(for: comic.sourceKey)
            ?? ComicListDisplayPreferences.defaultDisplayFields
        return Array(fields.prefix(ComicListDisplayPreferences.maxSelectedFields))
    }

    private var resolvedIsFavorited: Bool {
        guard showFavoriteBadge else { return false }
        if let isFavorited {
            return isFavorited
        }
        if let favoriteStatusStore {
            return favoriteStatusStore.isFavorited(comic)
        }
        return appViewModel?.isComicFavorited(comic) ?? false
    }

    private var enrichTaskIdentity: String {
        let fieldKeys = requestedDisplayFields.map(\.rawValue).joined(separator: ",")
        return "\(comic.uniqueID)|\(fieldKeys)"
    }

    private var displayedTags: [String] {
        let rawTags: [String]
        if !displayComic.tags.isEmpty {
            rawTags = displayComic.tags
        } else {
            rawTags = metadataEnricher?.detailMetadata(for: comic)?.extraTags ?? []
        }

        var seen: Set<String> = []
        var result: [String] = []
        for raw in rawTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            guard lower != "null", lower != "undefined", lower != "[object object]" else { continue }
            if seen.insert(lower).inserted {
                result.append(trimmed)
                if result.count >= 8 { break }
            }
        }
        return result
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 12) {
                AsyncCachedImage(
                    url: displayComic.cover,
                    sourceKey: displayComic.sourceKey,
                    comicId: displayComic.id,
                    imageCache: imageCache,
                    maxPixelSize: 640
                )
                .frame(width: resolvedWidth, height: posterHeight)
                .clipped()
                .overlay(alignment: .topLeading) {
                    if resolvedIsFavorited {
                        Image(systemName: "bell.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.yellow)
                            .padding(7)
                            .background(.black.opacity(0.78), in: Circle())
                            .padding(10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let stars = displayComic.stars, stars > 0 {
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
                        .padding(10)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    let engagementMetric = showEngagementBadge ? displayComic.preferredEngagementMetric : nil
                    if (badgeText?.isEmpty == false) || engagementMetric != nil {
                        HStack(spacing: 8) {
                            if let badgeText, !badgeText.isEmpty {
                                Text(badgeText)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.78), in: Capsule())
                            }

                            if let metric = engagementMetric {
                                HStack(spacing: 4) {
                                    Image(systemName: metric.isLikes ? "heart.fill" : "bookmark.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(metric.isLikes ? .pink : .orange)
                                    Text(Comic.formatCompactCount(metric.count))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.black.opacity(0.78), in: Capsule())
                            }
                        }
                        .padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isFocused ? Color.white : Color.white.opacity(0.14),
                            lineWidth: isFocused ? 4 : 1
                        )
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(displayComic.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    ForEach(requestedDisplayFields, id: \.self) { field in
                        displayFieldView(for: field)
                    }

                    Spacer(minLength: 0)
                }
                .frame(width: resolvedWidth, alignment: .leading)
            }
            .frame(width: resolvedWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(TVPosterCardButtonStyle())
        .contextMenu {
            menuContent()
        }
        .task(id: enrichTaskIdentity) {
            await metadataEnricher?.enrichIfNeeded(comic, requestedFields: requestedDisplayFields)
        }
    }

    @ViewBuilder
    private func displayFieldView(for field: ComicListDisplayField) -> some View {
        switch field {
        case .tags:
            if !displayedTags.isEmpty {
                ComicCardTagFlowLayout(horizontalSpacing: 6, verticalSpacing: 6, maxRows: 2) {
                    ForEach(displayedTags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                .white.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                }
                .padding(.top, 2)
            }
        default:
            if let line = resolvedMetadataLine(for: field), !line.isEmpty {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(fieldColor(for: field))
                    .lineLimit(1)
            }
        }
    }

    private func resolvedMetadataLine(for field: ComicListDisplayField) -> String? {
        let sourceName = appViewModel?.sourceDisplayName(for: comic.sourceKey)
        if let line = metadataEnricher?.displayLine(for: field, comic: comic, sourceName: sourceName),
           !line.isEmpty {
            return line
        }

        switch field {
        case .subtitle:
            if let subtitle = displayComic.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !subtitle.isEmpty {
                return subtitle
            }
            if !requestedDisplayFields.contains(.descriptionOrLatest) {
                let desc = displayComic.description.trimmingCharacters(in: .whitespacesAndNewlines)
                return desc.isEmpty ? nil : desc
            }
            return nil
        case .descriptionOrLatest:
            let desc = displayComic.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return desc.isEmpty ? nil : desc
        case .sourceName:
            return sourceName ?? displayComic.sourceKey
        case .author:
            return displayComic.author
        case .updatedAt:
            guard let updated = displayComic.updateTime?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !updated.isEmpty else { return nil }
            return updated.hasPrefix("更新") ? updated : "更新 \(updated)"
        case .pageCount:
            guard let pages = displayComic.maxPage, pages > 0 else { return nil }
            return "\(pages) 页"
        case .language:
            return displayComic.language
        case .status:
            return displayComic.status
        case .engagementCount:
            guard let metric = displayComic.preferredEngagementMetric else { return nil }
            let label = metric.isLikes ? "点赞" : "收藏"
            return "\(label) \(Comic.formatCompactCount(metric.count))"
        default:
            return nil
        }
    }

    private func fieldColor(for field: ComicListDisplayField) -> Color {
        switch field {
        case .sourceName:
            return .teal
        case .engagementCount:
            return .pink.opacity(0.9)
        default:
            return .secondary
        }
    }
}

/// Multi-row wrapping layout for comic tag pills on tvOS cards (`maxRows` capped to keep rows tidy).
private struct ComicCardTagFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6
    var maxRows: Int = 3

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let placement = computePlacement(maxWidth: maxWidth, subviews: subviews)
        return placement.size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let placement = computePlacement(maxWidth: bounds.width, subviews: subviews)
        for (index, item) in placement.frames.enumerated() {
            guard index < subviews.count else { break }
            guard let frame = item else {
                // Hide tags beyond `maxRows` outside visible bounds cleanly.
                subviews[index].place(
                    at: CGPoint(x: bounds.minX, y: bounds.maxY + 1000),
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
                continue
            }
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func computePlacement(
        maxWidth: CGFloat,
        subviews: Subviews
    ) -> (size: CGSize, frames: [CGRect?]) {
        var frames: [CGRect?] = Array(repeating: nil, count: subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        var currentRow = 1
        var usedWidth: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let measured = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(measured.width, maxWidth)

            if x > 0 && x + clampedWidth > maxWidth {
                currentRow += 1
                if currentRow > maxRows {
                    break
                }
                x = 0
                y += currentRowHeight + verticalSpacing
                currentRowHeight = 0
            }

            let frame = CGRect(x: x, y: y, width: clampedWidth, height: measured.height)
            frames[index] = frame
            usedWidth = max(usedWidth, frame.maxX)
            currentRowHeight = max(currentRowHeight, measured.height)
            x += clampedWidth + horizontalSpacing
        }

        let totalHeight = frames.contains(where: { $0 != nil }) ? (y + currentRowHeight) : 0
        return (CGSize(width: min(maxWidth, usedWidth), height: totalHeight), frames)
    }
}

extension ComicCardView where MenuContent == EmptyView {
    init(
        comic: Comic,
        imageCache: ImageCacheService,
        badgeText: String? = nil,
        showFavoriteBadge: Bool = false,
        showEngagementBadge: Bool = true,
        isFavorited: Bool? = nil,
        width: CGFloat? = nil,
        onSelect: @escaping () -> Void
    ) {
        self.comic = comic
        self.imageCache = imageCache
        self.badgeText = badgeText
        self.showFavoriteBadge = showFavoriteBadge
        self.showEngagementBadge = showEngagementBadge
        self.isFavorited = isFavorited
        self.width = width
        self.onSelect = onSelect
        self.menuContent = { EmptyView() }
    }
}
