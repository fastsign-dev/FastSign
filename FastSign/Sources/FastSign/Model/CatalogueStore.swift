import Foundation
import Observation

/// The public files, for when our store isn't answering.
enum FastSignFeeds {
    static let home = URL(string: "https://fastsign.dev/home.json")!          // picks, trending, latest (~30 KB)
    static let repoLite = URL(string: "https://fastsign.dev/repo.lite.json")! // AltStore format, newest 1,000 builds
    static let repoFull = URL(string: "https://fastsign.dev/repo.json")!      // AltStore format, every build (~5.8 MB gz)
    static let sourceName = "FastSign"
}

struct TrendingItem: Identifiable, Hashable, Sendable {
    var id: String { trend.appId }
    var rank: Int
    var trend: HomeFeed.Trend
    var build: CatalogueBuild?

    /// The same app with its newest build. What's popular right now is often a version behind.
    func resolved(in groups: [String: AppGroup]) -> TrendingItem {
        var item = self
        item.build = build.map { Grouping.current($0, in: groups) }
        return item
    }
}

/// All the apps: our store and every source, grouped by app.
@MainActor
@Observable
final class CatalogueStore {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var home: HomeFeed?
    private(set) var picks: [CatalogueBuild] = []
    private(set) var latest: [CatalogueBuild] = []
    private(set) var trending: [TrendingItem] = []
    /// The categories, the apps with the most builds first. Empty without the store.
    private(set) var categories: [CategoryShelf] = []
    private(set) var groups: [String: AppGroup] = [:]
    /// Lower-cased listed bundle ID -> lower-cased canonical group key for folded builds.
    @ObservationIgnored private var aliasGroupKey: [String: String] = [:]
    private(set) var buildCount = 0
    private(set) var fullyLoaded = false
    /// The same as `!fastSignBuilds.isEmpty`, but one that Latest can watch.
    private(set) var hasFastSignBuilds = false
    /// Everything's in and grouped. A moment after `fullyLoaded`, because grouping takes a bit.
    private(set) var groupsComplete = false
    /// The categories are real, either from now or from the last time you had FastSign open.
    private(set) var shelvesReady = false
    /// User-added AltStore sources (CatalogueStore+Sources.swift), in the order they were added.
    var sources: [SourceRecord] = []
    /// Apps each source lists that FastSign left out, by SourceRecord.id.
    var sourceSkipped: [String: [SkippedApp]] = [:]
    /// Sources being fetched right now, by SourceRecord.id.
    var refreshingSources: Set<String> = []
    /// The store is what's showing (false = the plain files).
    private(set) var usingFeed = false
    private(set) var feedIndex: FeedIndex?
    /// What each app is, from the app list, by group key.
    private(set) var appLines: [String: FeedAppLine] = [:]
    /// A line the user can act on ("Update FastSign ..."), else nil.
    private(set) var feedNotice: String?

    /// Discover has something to show.
    var hasBrowse: Bool { home != nil || feedIndex != nil }

    @ObservationIgnored private var fastSignBuilds: [CatalogueBuild] = [] {
        didSet {
            let nonEmpty = !fastSignBuilds.isEmpty
            if hasFastSignBuilds != nonEmpty { hasFastSignBuilds = nonEmpty }
        }
    }
    /// Every build each source lists, by SourceRecord.id: all of them join the catalogue.
    @ObservationIgnored var sourceBuilds: [String: [CatalogueBuild]] = [:]
    /// What each source's page lists: one build per app and build line (ParsedSource.rows).
    @ObservationIgnored var sourceRows: [String: [CatalogueBuild]] = [:]
    /// Those rows as its screens show them, kept up with the whole catalogue by each regroup.
    @ObservationIgnored var sourcePages: [String: SourcePage] = [:]
    /// Goes up when a source's page changes. The pages are too big for SwiftUI to watch.
    var sourceRowsVersion = 0
    /// Where FastSign's own catalogue gets its builds, as SourceLink.key.
    @ObservationIgnored private(set) var gatheredSources: Set<String> = []
    /// Reading the sources' last good copies, once per launch.
    @ObservationIgnored var restoring: Task<Void, Never>?
    /// Every saved source has been read. If an app isn't here now, it isn't coming.
    @ObservationIgnored var sourcesRead = false
    /// What was found inside files the user's sources list, by peekKey (lookInside).
    @ObservationIgnored var peeked: [String: PeekedFiles] = Disk.load([String: PeekedFiles].self, "peeked.json", in: .caches) ?? [:]
    /// Files that couldn't be reached: asked about again the next time FastSign opens.
    @ObservationIgnored var peekLater: Set<String> = []
    @ObservationIgnored var lookingInside = false
    /// Library's apps, from AppModel.
    @ObservationIgnored var installedApps: () -> [InstalledApp] = { [] }
    /// A DEBUG lens's fake sources are showing: nothing is fetched or written to disk.
    @ObservationIgnored var sourcesFixture = false
    @ObservationIgnored private let feed = OfficialFeed.make()
    @ObservationIgnored private var feedTrending: [TrendingItem]?
    @ObservationIgnored private var inFlight = false
    /// The feed's last check got an answer.
    @ObservationIgnored private var feedAnswered = true
    @ObservationIgnored private var searchIndex = SearchIndex()
    /// The last regroup, which the next one starts from.
    @ObservationIgnored private var lastPass = Grouping.Pass()
    /// The last launch's first screen, until the whole catalogue is grouped (DiscoverSnapshot).
    @ObservationIgnored private var snapshot: DiscoverSnapshot?

    /// Reading the snapshot starts with the app, alongside everything else load() does first.
    @ObservationIgnored private var snapshotRead: Task<DiscoverSnapshot?, Never>? = Task { await DiscoverSnapshot.restore() }

    init() {
        sources = Disk.loadList(SourceRecord.self, "sources.json") ?? []
        sourcesRead = sources.isEmpty
    }

    // MARK: Lookup

    func group(for bundleID: String) -> AppGroup? {
        let key = bundleID.lowercased()
        return groups[key] ?? aliasGroupKey[key].flatMap { groups[$0] }
    }

    /// The app a Library record's updates come from (InstalledApp.group).
    func group(for app: InstalledApp) -> AppGroup? { app.group { group(for: $0) } }

    /// The fallback is only worked out when the app has no group yet.
    func displayName(for bundleID: String, fallback: @autoclosure () -> String) -> String {
        group(for: bundleID)?.name ?? fallback()
    }

    /// The app's best icon, the same one everywhere.
    func iconURL(for build: CatalogueBuild) -> URL? {
        group(for: build.groupKey)?.iconURL ?? build.iconURL
    }

    /// Cached per group when the catalogue is built (AppGroup.variant(of:)).
    func variant(of build: CatalogueBuild) -> String? {
        if let group = group(for: build.groupKey) { return group.variant(of: build) }
        return NameCleaner.variant(build, groupName: NameCleaner.base(build.rawName))
    }

    /// What Get installs for this row. Never older than what we'd call an update.
    func current(_ build: CatalogueBuild) -> CatalogueBuild { Grouping.current(build, in: groups) }

    /// Fill gaps a home-feed build has (min iOS) from the full catalogue.
    func enriched(_ build: CatalogueBuild) -> CatalogueBuild {
        guard build.minOS == nil, let group = group(for: build.groupKey),
              let match = group.builds.first(where: { $0.id == build.id }) else { return build }
        var filled = build
        filled.minOS = match.minOS
        return filled
    }

    /// Searches in the background. If you type something else, the old one stops, so throw away what it gives you.
    func search(_ query: String, limit: Int = 60) async -> [SearchHit] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let index = searchIndex
        let task = Task.detached(priority: .userInitiated) { index.search(query, limit: limit) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: Loading

    /// `quietly`: we're only trying again, so leave the message up until there's something better.
    func load(force: Bool = false, quietly: Bool = false) async {
        if inFlight { return }
        if phase == .ready && !force { return }
        inFlight = true
        defer { inFlight = false }
        if !hasBrowse && !quietly { phase = .loading }
        LaunchTiming.mark("load")
        if let read = snapshotRead {
            snapshotRead = nil
            if !fullyLoaded, let saved = await read.value {
                snapshot = saved
                LaunchTiming.mark("snapshot \(saved.builds.count)")
                regroup()
            }
        }
        // Sources join in as they're read. Nothing waits for them.
        Task { await restoreSources() }

        guard let feed else {
            // No store in this build: the sources are the whole catalogue.
            phase = .ready
            fullyLoaded = true
            await restoreSources()
            regroup()       // even with none, so that Search knows there's nothing more to come
            return await refreshSources()
        }
        // Cache first: the last good index and catalogue paint before any request.
        if feedIndex == nil {
            LaunchTiming.mark("restore")
            await feed.restore { event in await self.handle(event) }
        }
        await ask(feed, force: force)
        guard usingFeed else { return await loadPublic(force: force) }
        phase = .ready
        if fastSignBuilds.isEmpty {
            // Discover came from the feed but the catalogue didn't: search the public repo meanwhile.
            await loadPublicRepos()
        } else {
            await loadUserSources()
        }
    }

    enum RefreshResult: Equatable {
        case upToDate
        case added(Int)       // builds that weren't in the catalogue before
        case failed
    }

    /// Pull to refresh. The spinner only waits for the first small answer, which already says how many builds are new.
    /// The rest comes in after.
    func pullToRefresh() async -> RefreshResult {
        let started = ContinuousClock.now
        Task { await refreshSources(force: true) }
        let result: RefreshResult
        if usingFeed, let feed {
            // Two at once would get in each other's way, so let the other one finish. It gives up by itself.
            while inFlight, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            if inFlight { return .failed }
            inFlight = true     // now, not when the task below gets going
            let before = feedIndex?.count
            let answer = await firstAnswer(feed)
            switch answer {
            case .index(let index):
                let added = before.map { index.count - $0 } ?? 0
                result = added > 0 ? .added(added) : .upToDate
            case .finished(let failed):
                result = failed ? .failed : .upToDate
            }
        } else {
            // The public fallback files have no index to ask first.
            await load(force: true)
            if case .failed = phase { result = .failed } else { result = .upToDate }
        }
        // Never quicker than a beat, so it reads as a check rather than a flicker.
        let spent = ContinuousClock.now - started
        if spent < .milliseconds(400) { try? await Task.sleep(for: .milliseconds(400) - spent) }
        return result
    }

    private enum FirstAnswer { case index(FeedIndex), finished(failed: Bool) }

    /// Refreshes everything, but answers as soon as it knows if there's anything new. The caller sets `inFlight`.
    private func firstAnswer(_ feed: any CatalogueFeed) async -> FirstAnswer {
        await withCheckedContinuation { (continuation: CheckedContinuation<FirstAnswer, Never>) in
            let once = Once(continuation)
            Task {
                var failed = false
                do {
                    try await feed.refresh(force: true) { event in
                        await self.handle(event)
                        if case .index(let index) = event { await once.resume(.index(index)) }
                    }
                    feedNotice = nil
                } catch {
                    feedNotice = (error as? FeedFailure)?.notice
                    failed = true
                }
                inFlight = false
                once.resume(.finished(failed: failed))
            }
        }
    }

    /// Resumes a continuation the first time only.
    @MainActor private final class Once {
        private var continuation: CheckedContinuation<FirstAnswer, Never>?
        init(_ continuation: CheckedContinuation<FirstAnswer, Never>) { self.continuation = continuation }
        func resume(_ answer: FirstAnswer) {
            continuation?.resume(returning: answer)
            continuation = nil
        }
    }

    /// Gets everything up to date. Fast if nothing's changed. false if something couldn't be reached.
    func revalidate() async -> Bool {
        while inFlight, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        if phase != .ready {
            var failed = false
            if case .failed = phase { failed = true }
            await load(quietly: failed)
        } else {
            async let sources: Void = refreshSources()
            // Also when we're on the public files, so the store can take over once it's back.
            if let feed, !inFlight {
                inFlight = true
                await ask(feed, force: false)
                inFlight = false
            }
            await sources
        }
        let silent = sources.filter { $0.problem != nil }.count
        FSLog.engine.notice("catalogue checked: feed \(self.feedAnswered ? "answered" : "silent", privacy: .public), \(self.sources.count - silent) of \(self.sources.count) sources did")
        return phase == .ready && feedAnswered && silent == 0
    }

    private func ask(_ feed: any CatalogueFeed, force: Bool) async {
        do {
            try await feed.refresh(force: force) { event in await self.handle(event) }
            feedNotice = nil
            feedAnswered = true
        } catch {
            feedNotice = error.notice
            feedAnswered = false
        }
    }

    /// Waits until everything's grouped and saved.
    func settled() async {
        while regrouping, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func handle(_ event: FeedEvent) {
        switch event {
        case .index(let index):
            LaunchTiming.mark("index")
            feedIndex = index
            usingFeed = true
            home = nil
            let base = index.hostedBase
            picks = (index.picks ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            latest = (index.newest ?? []).compactMap { FeedParse.build(from: $0, hostedBase: base) }
            feedTrending = (index.trending ?? []).enumerated().compactMap { position, row in
                guard let build = FeedParse.build(from: row, hostedBase: base) else { return nil }
                return TrendingItem(rank: position + 1,
                                    trend: .init(appId: row.id, name: build.rawName, downloads: row.downloads ?? 0),
                                    build: build)
            }
            if phase != .ready { phase = .ready }
            regroup()
        case .builds(let builds, let complete):
            LaunchTiming.mark("builds \(builds.count) complete=\(complete)")
            fastSignBuilds = builds
            // Streaming sends many of these: only notify observers when the flag really changes.
            let full = complete && !builds.isEmpty
            if fullyLoaded != full { fullyLoaded = full }
            regroup()
        case .apps(let lines):
            appLines = lines
        }
    }

    /// What the app is. Our store says it first, otherwise a source does.
    func about(for group: AppGroup) -> AppAbout? {
        AppAbout.resolve(line: appLines[group.id], builds: group.builds)
    }

    /// What's different about this build, or nil if there's nothing to say.
    func buildNote(_ build: CatalogueBuild) -> String? {
        // If there's no app list, the server is an old one that doesn't clean up the uploaders' text. So don't show it.
        // Sources get cleaned up here.
        if build.sourceID == nil && appLines.isEmpty { return nil }
        return build.note.map(SourceNotes.withoutAppleIDAdvice).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The public files, so FastSign still works without the store.
    private func loadPublic(force: Bool) async {
        // 1. Cached copies first, so Discover paints instantly on later launches.
        if !force, home == nil {
            if let cached = Disk.loadData("home.json", in: .caches), let feed = try? JSONDecoder().decode(HomeFeed.self, from: cached) {
                apply(home: feed)
            }
            if let cached = await Task.detached(priority: .utility, operation: { Disk.loadData("repo.json", in: .caches) }).value {
                let builds = await Self.decodeRepo(cached, sourceURL: FastSignFeeds.repoFull, fallback: FastSignFeeds.sourceName)
                if !builds.isEmpty { fastSignBuilds = builds; fullyLoaded = true; regroup() }
            }
        }

        // 2. Home feed (small).
        do {
            let data = try await Net.get(FastSignFeeds.home)
            let feed = try JSONDecoder().decode(HomeFeed.self, from: data)
            Disk.saveData(data, "home.json", in: .caches)
            apply(home: feed)
        } catch {
            if home == nil {
                phase = .failed(feedNotice ?? "Couldn't reach fastsign.dev. Check your connection and try again.")
                return
            }
        }
        phase = .ready
        await loadPublicRepos()
    }

    /// Lite repo for grouping, then the full repo for search and every build.
    private func loadPublicRepos() async {
        if !fullyLoaded, let data = try? await Net.get(FastSignFeeds.repoLite) {
            let builds = await Self.decodeRepo(data, sourceURL: FastSignFeeds.repoLite, fallback: FastSignFeeds.sourceName)
            if !builds.isEmpty { fastSignBuilds = builds; regroup() }
        }
        await loadUserSources()
        if let data = try? await Net.get(FastSignFeeds.repoFull, timeout: 120) {
            let builds = await Self.decodeRepo(data, sourceURL: FastSignFeeds.repoFull, fallback: FastSignFeeds.sourceName)
            if !builds.isEmpty {
                fastSignBuilds = builds
                fullyLoaded = true
                regroup()
                Task.detached(priority: .utility) { Disk.saveData(data, "repo.json", in: .caches) }
            }
        }
    }

    private func apply(home feed: HomeFeed) {
        home = feed
        picks = feed.picks.compactMap(FeedParse.build(from:))
        latest = feed.apps.compactMap(FeedParse.build(from:))
        regroup()
    }

    nonisolated private static func decodeRepo(_ data: Data, sourceURL: URL, fallback: String?) async -> [CatalogueBuild] {
        await Task.detached(priority: .utility) {
            guard let feed = try? JSONDecoder().decode(AltSource.self, from: data) else { return [] }
            return FeedParse.builds(from: feed, sourceURL: sourceURL, fallbackSource: fallback)
        }.value
    }

    @ObservationIgnored private var regrouping = false
    @ObservationIgnored private var regroupAgain = false

    /// Groups about 20,000 builds in the background. Only one at a time. If something changes meanwhile, it runs once
    /// more at the end. Everything lands at once, not row by row.
    func regroup() {
        if regrouping { regroupAgain = true; return }
        regrouping = true
        Task {
            repeat {
                regroupAgain = false
                let result = await startPass().value
                publish(result)
                LaunchTiming.mark("regroup published complete=\(result.complete)")
            } while regroupAgain
            regrouping = false
            lookInside()
        }
    }

    /// Nothing else should hold on to the old catalogue, or the main actor has to clean it up.
    private func startPass() -> Task<Computed, Never> {
        // Passing these along is free. Putting them together happens in the background.
        let input = RegroupInput(complete: fullyLoaded, sourcesRead: sourcesRead, picks: picks, latest: latest, fastSign: fastSignBuilds,
                                 sources: sourceBuilds, sourceRows: sourceRows, sourcePages: sourcePages,
                                 last: lastPass, lastIndex: searchIndex, peeked: peeked,
                                 snapshot: fullyLoaded ? nil : snapshot,
                                 saveSnapshot: fullyLoaded && usingFeed && !sourcesFixture,
                                 trends: home?.trending ?? [], presetTrending: feedTrending,
                                 categoryLabels: usingFeed ? (feedIndex?.categories ?? []) : [])
        LaunchTiming.mark("regroup start \(input.fastSign.count)")
        return Task.detached(priority: .userInitiated) { Self.compute(input) }
    }

    private func publish(_ result: Computed) {
        if result.complete { snapshot = nil }
        // Even throwing away a big catalogue takes a moment, so do that somewhere else.
        let old = (searchIndex, lastPass, groups)
        defer {
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(1))
                withExtendedLifetime(old) {}
            }
        }
        lastPass = result.pass
        gatheredSources = result.gathered
        // If a source changed while this ran, leave it. We're about to do it again anyway.
        let pages = result.pages.filter { id, page in page.isMade(of: sourceRows[id]) && sourcePages[id] !== page }
        if !pages.isEmpty {
            sourcePages.merge(pages) { $1 }
            sourceRowsVersion &+= 1
        }
        if let saved = result.snapshot { Task.detached(priority: .utility) { saved.save() } }
        searchIndex = result.searchIndex
        aliasGroupKey = result.aliasGroupKey
        groups = result.pass.groups
        if buildCount != result.buildCount { buildCount = result.buildCount }
        if trending != result.trending { trending = result.trending }
        if categories != result.categories { categories = result.categories }
        let whole = result.complete && result.sourcesRead
        if groupsComplete != whole { groupsComplete = whole }
        let ready = result.complete || result.fromSnapshot
        if shelvesReady != ready { shelvesReady = ready }
    }

    private struct RegroupInput: Sendable {
        var complete: Bool
        var sourcesRead: Bool
        var picks: [CatalogueBuild]
        var latest: [CatalogueBuild]
        var fastSign: [CatalogueBuild]
        var sources: [String: [CatalogueBuild]]
        var sourceRows: [String: [CatalogueBuild]]
        var sourcePages: [String: SourcePage]
        var last: Grouping.Pass
        var lastIndex: SearchIndex
        var peeked: [String: PeekedFiles]
        var snapshot: DiscoverSnapshot?
        var saveSnapshot: Bool
        var trends: [HomeFeed.Trend]
        var presetTrending: [TrendingItem]?
        var categoryLabels: [[String]]
    }

    private struct Computed: Sendable {
        var complete = false
        var sourcesRead = false
        var pass: Grouping.Pass
        var pages: [String: SourcePage]
        var gathered: Set<String>
        var aliasGroupKey: [String: String] = [:]
        var buildCount: Int
        var trending: [TrendingItem]
        var searchIndex: SearchIndex
        var categories: [CategoryShelf] = []
        var fromSnapshot = false
        var snapshot: DiscoverSnapshot?
    }

    nonisolated private static func compute(_ input: RegroupInput) -> Computed {
        // Home builds first so picks keep their pick note when deduplicated by download URL.
        var all = input.picks + input.latest + input.fastSign
        for list in input.sources.values {
            all += input.peeked.isEmpty ? list : list.map { build in
                guard let found = input.peeked[Self.peekKey(build)] else { return build }
                var build = build
                build.peeked = found
                return build
            }
        }
        // Last launch's builds for the first screen; grouping drops the ones the index also has.
        if let snapshot = input.snapshot { all += snapshot.builds }
        LaunchTiming.mark("compute begin \(all.count)")
        let pass = Grouping.pass(all, after: input.last)
        let groups = pass.groups
        let aliasGroupKey = Grouping.aliases(all, groups: groups)
        LaunchTiming.mark("compute grouped \(groups.count)")
        let count = groups.values.reduce(0) { $0 + $1.builds.count }
        let index = SearchIndex.build(groups, after: input.lastIndex)
        LaunchTiming.mark("compute indexed")
        let pages = Dictionary(uniqueKeysWithValues: input.sourceRows.map { id, rows in
            (id, SourcePage.make(rows: rows, groups: groups, last: input.sourcePages[id]))
        })
        let addresses = Set(groups.values.lazy.flatMap(\.builds).filter { $0.sourceID == nil }.compactMap(\.sourceURL))
        LaunchTiming.mark("compute pages")
        let fromSnapshot = !input.complete && input.snapshot.map { !$0.shelves.isEmpty } == true
        let shelves = fromSnapshot ? input.snapshot!.shelves : CategoryShelf.shelves(labels: input.categoryLabels, groups: groups)
        LaunchTiming.mark("compute shelves")
        // Popular points at one upload, which can be a version behind.
        let trending: [TrendingItem]
        if let presetTrending = input.presetTrending {
            trending = presetTrending.map { $0.resolved(in: groups) }
        } else {
            var byName: [String: CatalogueBuild] = [:]
            for build in input.fastSign where byName[build.rawName] == nil { byName[build.rawName] = build }
            // Popular only has names, so look up each one.
            trending = input.trends.enumerated().map { position, trend in
                TrendingItem(rank: position + 1, trend: trend, build: byName[trend.name]).resolved(in: groups)
            }
        }
        let saved = input.saveSnapshot && !shelves.isEmpty
            ? DiscoverSnapshot.make(shelves: shelves, groups: groups, picks: input.picks, latest: input.latest, trending: trending)
            : nil
        return Computed(complete: input.complete, sourcesRead: input.sourcesRead, pass: pass, pages: pages,
                        gathered: Set(addresses.map(SourceLink.key)), aliasGroupKey: aliasGroupKey, buildCount: count, trending: trending,
                        searchIndex: index, categories: shelves, fromSnapshot: fromSnapshot, snapshot: saved)
    }
}

// MARK: - Latest timeline

/// What the Latest timeline builds from, captured on the main actor before sorting off it.
struct LatestTimelineSource: Sendable {
    var builds: [CatalogueBuild]
    var partial: Bool
}

extension CatalogueStore {
    /// 0: nothing yet. 1: only the newest. 2: everything. It never goes back from 2, so the page doesn't change while
    /// you're reading.
    var latestTimelineStage: Int {
        if fullyLoaded && hasFastSignBuilds { return 2 }
        if !latest.isEmpty || hasFastSignBuilds { return 1 }
        return 0
    }

    /// Only our own store, no sources. The newest builds until the rest is there.
    var latestTimelineSource: LatestTimelineSource {
        if fullyLoaded && !fastSignBuilds.isEmpty {
            return LatestTimelineSource(builds: fastSignBuilds, partial: false)
        }
        if !latest.isEmpty {
            return LatestTimelineSource(builds: latest, partial: true)
        }
        return LatestTimelineSource(builds: fastSignBuilds, partial: !fullyLoaded)
    }

    /// Sorts and groups everything in the background, and gives you one list that never changes.
    func makeLatestTimeline(now: Date = .now, timeZone: TimeZone = .current) async -> LatestTimeline {
        let source = latestTimelineSource
        return await Task.detached(priority: .userInitiated) {
            LatestTimeline(builds: source.builds, partial: source.partial, now: now, timeZone: timeZone)
        }.value
    }
}

// MARK: - Small helpers

enum Net {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadRevalidatingCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, timeout: TimeInterval = 30) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// JSON files in Documents and Caches. No SwiftData, it doesn't build here.
enum Disk {
    enum Place { case documents, caches }

    static func url(_ name: String, in place: Place) -> URL {
        let dir = place == .documents ? URL.documentsDirectory : URL.cachesDirectory
        return dir.appending(path: name)
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String, in place: Place = .documents) -> T? {
        let file = url(name, in: place)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        LibraryStorage.quarantine(file)   // set aside, so the next save can't destroy it
        return nil
    }

    /// Keeps everything it can read. If something had to go, the original is kept too.
    static func loadList<T: Decodable>(_ type: T.Type, _ name: String, in place: Place = .documents) -> [T]? {
        let file = url(name, in: place)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let list = try? JSONDecoder().decode([T].self, from: data) { return list }
        guard let partial = LibraryStorage.decodeList(T.self, from: data) else {
            LibraryStorage.quarantine(file)
            return nil
        }
        LibraryStorage.quarantine(file, keepOriginal: true)
        return partial.items
    }

    static func save<T: Encodable>(_ value: T, _ name: String, in place: Place = .documents) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(name, in: place), options: .atomic)
    }

    static func loadData(_ name: String, in place: Place) -> Data? {
        try? Data(contentsOf: url(name, in: place))
    }

    static func saveData(_ data: Data, _ name: String, in place: Place) {
        try? data.write(to: url(name, in: place), options: .atomic)
    }

    static func delete(_ name: String, in place: Place = .documents) {
        try? FileManager.default.removeItem(at: url(name, in: place))
    }
}
