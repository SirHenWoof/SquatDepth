import ImageIO
import SwiftUI

/// The history list (T3.4). Hosted in ImportView's NavigationStack, outside the Phase machine. Reads only
/// `HistoryListPresentation` (via the model) for its text; the keep-videos toggle writes `settings` directly.
struct HistoryListView: View {
    let model: HistoryListModel
    let settings: UserDefaultsHistorySettings

    @State private var keepVideos: Bool
    @State private var confirmsDeleteAll = false

    init(model: HistoryListModel, settings: UserDefaultsHistorySettings) {
        self.model = model
        self.settings = settings
        _keepVideos = State(initialValue: settings.keepVideos)
    }

    private var presentation: HistoryListPresentation { model.presentation }

    private var keepVideosBinding: Binding<Bool> {
        Binding(get: { keepVideos }, set: { value in
            keepVideos = value
            settings.keepVideos = value
        })
    }

    var body: some View {
        List {
            Section {
                Toggle(Copy.keepVideosToggle, isOn: keepVideosBinding)
            } footer: {
                Text(Copy.keepVideosFootnote)
            }

            if model.loadState == .failed {
                Section { message(Copy.historyLoadFailed) }
            }
            if let error = model.actionError {
                Section { message(error) }
            }

            if presentation.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(Copy.historyEmptyTitle).font(.headline)
                        Text(Copy.historyEmptyMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .accessibilityElement(children: .combine)
                }
            } else {
                Section {
                    ForEach(presentation.rows) { row in
                        rowView(row)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if row.canDelete, let id = row.entryID {
                                    Button(role: .destructive) {
                                        Task { await model.delete(id: id) }
                                    } label: {
                                        Label(Copy.historyDelete, systemImage: "trash")
                                    }
                                }
                            }
                    }
                } footer: {
                    if let storage = presentation.storageText { Text(storage) }
                }
            }
        }
        .navigationTitle(Copy.historyTitle)
        .navigationDestination(isPresented: detailIsPresented) {
            if let detail = model.detail { detailView(for: detail) }
        }
        .toolbar {
            if presentation.canDeleteAll {
                ToolbarItem(placement: .destructiveAction) {
                    Button(Copy.historyDeleteAll, role: .destructive) { confirmsDeleteAll = true }
                }
            }
        }
        .confirmationDialog(Copy.historyDeleteAllConfirmTitle, isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button(Copy.historyDeleteAll, role: .destructive) {
                Task { await model.deleteAll() }
            }
            Button(Copy.historyDeleteAllCancel, role: .cancel) {}
        } message: {
            Text(Copy.historyDeleteAllConfirmMessage)
        }
        .task { await model.load() }
        .onChange(of: model.actionError) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    /// Entry rows are buttons that push the detail; unreadable rows are plain.
    @ViewBuilder private func rowView(_ row: HistoryListPresentation.Row) -> some View {
        let content = HistoryRowView(row: row, thumbnailURL: model.thumbnailURL(for: row))
        if model.canOpen(row) {
            Button { model.open(row) } label: {
                HStack {
                    content
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    /// The back button (or a swipe back) pops via the binding; Done and a delete pop via the model.
    private var detailIsPresented: Binding<Bool> {
        Binding(get: { model.detail != nil }, set: { if !$0 { model.closeDetail() } })
    }

    /// The pushed T3.5 detail. Done pops; a delete pops and reloads the list. Test seam (HistoryListNavigationTests).
    func detailView(for detail: HistoryDetailModel) -> HistoryDetailView {
        HistoryDetailView(
            model: detail, onDone: { model.closeDetail() },
            onDeleted: { model.detailDeleted() })
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.red)
    }
}

/// One history row: thumbnail, date, rep counts, "Video not kept". A single accessibility element.
struct HistoryRowView: View {
    let row: HistoryListPresentation.Row
    let thumbnailURL: URL?

    var body: some View {
        HStack(spacing: 12) {
            HistoryThumbnailView(url: thumbnailURL, isUnreadable: row.isUnreadable)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.headline)
                Text(row.detail)
                    .font(.subheadline)
                    .foregroundStyle(row.isUnreadable ? Color.orange : Color.secondary)
                if let note = row.videoNote {
                    Label(note, systemImage: "video.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }
}

/// The 320 px JPEG thumbnail, decoded off the main actor; a placeholder symbol while loading, when the file is
/// missing/empty (a save without a grabbed frame) and for unreadable rows.
struct HistoryThumbnailView: View {
    let url: URL?
    let isUnreadable: Bool
    @State private var image: CGImage?

    static let size = CGSize(width: 64, height: 64)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: isUnreadable ? "exclamationmark.triangle" : "figure.strengthtraining.traditional")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await Self.decode(url)
        }
    }

    nonisolated static func decode(_ url: URL) async -> CGImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }.value
    }
}
