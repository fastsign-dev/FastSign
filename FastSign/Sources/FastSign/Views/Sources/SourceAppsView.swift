import SwiftUI

struct SourceAppsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let sourceID: String
    @AppStorage(SourceOrder.storageKey) private var order = SourceOrder.newest
    @ViewState private var confirmRemove = false
    @ViewState private var showTitle = false
    @ViewState private var query = ""
    @ViewState private var search = SourceQuery()
    /// What matches `searched`; nil until something is typed.
    @ViewState private var found: [CatalogueBuild]?
    @ViewState private var searched = ""

    var body: some View {
        Group {
            if let source = model.catalogue.sources.first(where: { $0.id == sourceID }) {
                content(source)
            } else {
                EmptyState(title: "Source removed").frame(maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ source: SourceRecord) -> some View {
        let catalogue = model.catalogue
        let page = catalogue.page(source.id)
        let apps = page.apps
        let query = query.trimmed
        let shown = query.isEmpty ? page.apps(in: order) : found ?? page.apps(in: order)
        let skipped = catalogue.sourceSkipped[source.id] ?? []
        let icons = apps.prefix(4).compactMap { catalogue.iconURL(for: catalogue.current($0)) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceHero(name: source.name, iconURL: source.iconURL, apps: icons, url: source.url) {
                    VStack(spacing: 4) {
                        if let problem = source.problem {
                            Text(problem + " Showing the last copy.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.failure)
                                .multilineTextAlignment(.center)
                        }
                        if catalogue.gathers(source.url) {
                            Text("FastSign already includes this source.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .padding(.horizontal, layout.margin)
                FactStrip(facts: facts(source, page: page), fill: .clear)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                if apps.isEmpty {
                    Text("This source has no apps right now.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, layout.margin)
                } else {
                    // A short list is quicker to read than to search.
                    if apps.count > 12 {
                        SourceSearchField(text: $query, prompt: "Search \(source.name)")
                            .padding(.horizontal, layout.margin)
                            .padding(.bottom, Theme.margin)
                    }
                    if shown.isEmpty {
                        Text("Nothing here matches \u{201C}\(searched)\u{201D}.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, layout.margin)
                    } else {
                        SourceAppList(apps: shown)
                            .id(query.isEmpty ? order.rawValue : "search " + searched)
                            .rowCard(margin: layout.margin)
                    }
                }
                if !skipped.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(skipped.count == 1 ? "1 app here couldn't be read, so it's left out."
                                                : "\(skipped.count) apps here couldn't be read, so they're left out.")
                        Text(skipped.prefix(12).map(\.name).joined(separator: ", "))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.immediately)
        .modifier(TitleOnScroll(show: $showTitle, threshold: 200))
        .background {
            // The app page's glow, from the source's icon or, without one, its first app's.
            PaletteReader(url: source.iconURL ?? icons.first) { IconGlow(palette: $0) }
        }
        .refreshable { await catalogue.refreshSources(force: true, only: [source.id]) }
        .task(id: SourceQuery.Key(query: query, version: catalogue.sourceRowsVersion)) {
            guard !query.isEmpty else { return found = nil }
            guard let hits = await search.run(query, in: catalogue, source: source.id) else { return }
            (found, searched) = (hits, query)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(source.name).font(.headline).lineLimit(1)
                    .opacity(showTitle ? 1 : 0)
                    .accessibilityHidden(!showTitle)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if apps.count > 1 {
                        Picker("Sort By", selection: $order) {
                            Text("Newest First").tag(SourceOrder.newest)
                            Text("A to Z").tag(SourceOrder.name)
                        }
                    }
                    Button("Copy Link", systemImage: "doc.on.doc") { SourceText.copyLink(source) }
                    Button("Remove Source", systemImage: "trash", role: .destructive) { confirmRemove = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove \(source.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Source", role: .destructive) {
                dismiss()
                catalogue.removeSource(source)
            }
        } message: {
            Text("Its apps leave Discover and Search. Apps you've installed stay.")
        }
    }

    private func facts(_ source: SourceRecord, page: SourcePage) -> [FactStrip.Fact] {
        var facts = [FactStrip.Fact(label: "Apps", value: "\(page.apps.count)")]
        if let newest = SourceDates.day(page.newestDay) {
            facts.append(.init(label: "Newest", value: newest))
        }
        if let checked = source.refreshedAt {
            facts.append(.init(label: "Checked", value: SourceDates.short(checked)))
        }
        return facts
    }

}

/// A few hundred apps at a time. Nobody scrolls through ten thousand, and SwiftUI really doesn't like it.
private struct SourceAppList: View {
    @Environment(AppModel.self) private var model
    let apps: [CatalogueBuild]
    @ViewState private var limit = Self.step
    private static let step = 300

    var body: some View {
        let shown = apps.prefix(limit)
        let last = shown.last?.id
        // Well before the end, so the rest is there by the time it's scrolled to.
        let near = limit < apps.count ? shown.dropLast(Self.step / 3).last?.id : nil
        LazyVStack(spacing: 0) {
            ForEach(shown) { upload in
                row(upload, last: upload.id == last)
                    .onAppear { if upload.id == near || (near != nil && upload.id == last) { limit += Self.step } }
            }
        }
    }

    /// Always the newest build of the same thing, even if it's from another source.
    private func row(_ upload: CatalogueBuild, last: Bool) -> some View {
        let catalogue = model.catalogue
        let build = catalogue.current(upload)
        return BuildRow(build: build,
                        subtitle: SourceText.subtitle(build, in: catalogue, showSource: build.sourceID != upload.sourceID),
                        showsSeparator: !last) {
            RowGetButton(build: build)
        }
    }
}

/// The top of a source's page: its icon, name and address.
struct SourceHero<Detail: View>: View {
    let name: String
    let iconURL: URL?
    var apps: [URL] = []
    let url: URL
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        VStack(spacing: 6) {
            SourceIcon(url: iconURL, apps: apps, size: 112)
                .padding(.bottom, 10)
            Text(name)
                .font(.title.bold())
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(url.host() ?? url.absoluteString)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            detail()
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

enum SourceText {
    /// Row subtitles for source builds: "1.10.0 · Nightfall Repo".
    @MainActor
    static func subtitle(_ build: CatalogueBuild, in catalogue: CatalogueStore, showSource: Bool) -> String {
        let base = catalogue.variant(of: build) ?? build.version
        guard showSource, !build.sourceName.isEmpty else { return base }
        let source = build.sourceID != nil ? build.sourceName : FastSignFeeds.sourceName
        return base.isEmpty ? source : base + " \u{00B7} " + source
    }

    /// Copies the link, and remembers that it was us, so we don't offer to add it again.
    @MainActor
    static func copyLink(_ source: SourceRecord) {
        UIPasteboard.general.url = source.url
        SourceClipboard.shared.settle()
    }

    /// "12 apps", the number in Mono.
    static func appCount(_ count: Int, style: Font.TextStyle = .subheadline) -> Text {
        Text("\(count)").font(Mono.font(style)) + Text(count == 1 ? " app" : " apps")
    }
}
