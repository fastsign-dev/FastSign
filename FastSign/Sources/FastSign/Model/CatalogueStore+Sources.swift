import CryptoKit
import Foundation
import os

/// A source someone added. The list is in Documents/sources.json, and the last good copy of each one is in Caches, so
/// it works offline. Keep new fields optional, or older lists can't be read.
struct SourceRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var name: String
    var iconURL: URL?
    var appCount: Int
    var addedAt: Date
    var identifier: String? = nil
    /// The last time the source answered (with a new file or "not modified").
    var refreshedAt: Date? = nil
    /// The last refresh's failure in plain words (SourceProblem.message); nil when it answered.
    var problem: String? = nil
    /// Apps the source lists that FastSign couldn't read.
    var skipped: Int? = nil
    var etag: String? = nil
    /// When its server says the file last changed (Last-Modified, as it was sent).
    var modified: String? = nil
    /// How much came over the network the last time it sent its file (RefreshRules.age).
    var download: Int64? = nil

    var stamp: SourceStamp {
        get { SourceStamp(etag: etag, modified: modified) }
        set { (etag, modified) = (newValue.etag, newValue.modified) }
    }
}

/// What a server says to tell whether a file has changed since.
struct SourceStamp: Equatable, Sendable {
    var etag: String?
    var modified: String?
    var isEmpty: Bool { etag == nil && modified == nil }
}

/// A source fetched and parsed for Add Source's confirmation, not yet added.
struct SourceCandidate: Identifiable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var parsed: ParsedSource
    var file: SourceFile
    var stamp = SourceStamp()
    var download: Int64? = nil
}

extension CatalogueStore {
    // MARK: Reading

    /// The source's newest rows first, for its shelf on Discover.
    func newestApps(in id: String, limit: Int) -> [CatalogueBuild] { Array(page(id).newest.prefix(limit)) }

    func page(_ id: String) -> SourcePage {
        _ = sourceRowsVersion   // observed: redraw when the rows land
        return sourcePages[id] ?? .empty
    }

    /// Whichever source has something new comes first. One you just added counts as new.
    var sourcesByFreshness: [SourceRecord] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        // Dates are yyyy-MM-dd strings, so they compare in order as text.
        func fresh(_ source: SourceRecord) -> String {
            max(page(source.id).newestDay, day.string(from: source.addedAt))
        }
        return sources.map { ($0, fresh($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.addedAt > $1.0.addedAt }
            .map(\.0)
    }

    /// Every app from every source (or one of them), ready to search. Takes a moment, so not on the main actor.
    func sourceSearchRows(only id: String? = nil) async -> [SourceSearch.Source] {
        let wanted = sources.filter { id == nil || $0.id == id }.map { (name: id == nil ? $0.name : "", page: page($0.id)) }
        let groups = groups
        return await Task.detached(priority: .userInitiated) {
            wanted.map { SourceSearch.Source(name: SearchIndex.fold($0.name), rows: $0.page.searchRows(groups)) }
        }.value
    }

    func source(for build: CatalogueBuild) -> SourceRecord? {
        guard let id = build.sourceID else { return nil }
        return sources.first { $0.id == id }
    }

    // MARK: Loading

    /// Reads the saved copies when you open FastSign. Small ones first, so something shows up quickly.
    func restoreSources() async {
        guard !sourcesFixture else { return }
        if restoring == nil {
            let list = sources
            restoring = Task {
                let sized = await Task.detached { list.map { (record: $0, size: SourceCache.size($0.id)) } }.value
                for record in sized.filter({ $0.size > 0 }).sorted(by: { $0.size < $1.size }).map(\.record) {
                    let parsed = await Task.detached(priority: .userInitiated) {
                        SourceCache.load(record.id).flatMap { try? SourceParse.parse($0, sourceURL: record.url, sourceID: record.id) }
                    }.value
                    guard let parsed, sources.contains(where: { $0.id == record.id }) else { continue }
                    LaunchTiming.mark("source restored, \(parsed.builds.count) builds")
                    keep(parsed, for: record.id)
                    regroup()
                }
                guard !sourcesRead else { return }
                sourcesRead = true
                regroup()
            }
        }
        await restoring?.value
    }

    /// What we have saved, then refresh anything that's a few minutes old.
    func loadUserSources() async {
        await restoreSources()
        await refreshSources()
    }

    /// Gets every source that's due, four at a time. If one fails, it keeps its old copy and says why. `force` gets all
    /// of them, `only` just these.
    func refreshSources(force: Bool = false, only: Set<String>? = nil) async {
        guard !sourcesFixture else { return }
        await restoreSources()
        let due = sources.filter { record in
            (only?.contains(record.id) ?? true) && !refreshingSources.contains(record.id)
                && (force || RefreshRules.isDue(last: record.refreshedAt, failed: record.problem != nil,
                                                age: RefreshRules.age(download: record.download, conditional: !record.stamp.isEmpty)))
        }
        guard !due.isEmpty else { return }
        for record in due { refreshingSources.insert(record.id) }
        // Only a copy that's both showing and on disk may be told "not modified".
        let held = Set(due.filter { sourceBuilds[$0.id] != nil && SourceCache.exists($0.id) }.map(\.id))
        var changed = false
        await withTaskGroup(of: (String, SourceOutcome).self) { group in
            var next = 0
            func start(_ record: SourceRecord) -> @Sendable () async -> (String, SourceOutcome) {
                let held = held.contains(record.id)
                return { (record.id, await Self.fetch(record.url, id: record.id, stamp: held ? record.stamp : SourceStamp(), saving: true, held: held)) }
            }
            while next < min(4, due.count) { group.addTask(operation: start(due[next])); next += 1 }
            while let (id, outcome) = await group.next() {
                if case .fresh = outcome { changed = true }
                apply(outcome, to: id)
                if next < due.count { group.addTask(operation: start(due[next])); next += 1 }
            }
        }
        saveSources()
        // Nothing new, nothing redrawn: most checks end here.
        if changed { regroup() }
    }

    private func apply(_ outcome: SourceOutcome, to id: String) {
        refreshingSources.remove(id)
        guard let i = sources.firstIndex(where: { $0.id == id }) else {   // removed while it loaded
            SourceCache.remove(id)
            return
        }
        switch outcome {
        case .fresh(let parsed, _, let stamp, let download):
            keep(parsed, for: id)
            sources[i].name = parsed.name
            sources[i].iconURL = parsed.iconURL
            sources[i].identifier = parsed.identifier
            sources[i].appCount = parsed.appCount
            sources[i].skipped = parsed.skipped.count
            sources[i].stamp = stamp
            sources[i].download = download
            sources[i].refreshedAt = .now
            sources[i].problem = nil
        case .notModified(let stamp, let download):
            sources[i].stamp = stamp
            if let download { sources[i].download = download }
            sources[i].refreshedAt = .now
            sources[i].problem = nil
        case .failed(let problem):
            sources[i].problem = problem.message
        case .cancelled: break
        }
    }

    private func keep(_ parsed: ParsedSource, for id: String) {
        sourceBuilds[id] = parsed.builds
        sourceRows[id] = parsed.rows
        sourcePages[id] = parsed.page
        sourceSkipped[id] = parsed.skipped
        sourceRowsVersion &+= 1
    }

    // MARK: Looking inside

    /// Looks inside builds that might be an update, because titles lie. Only for apps you have, since a source can have
    /// thousands. We remember what we found.
    func lookInside() {
        guard !lookingInside, !sourcesFixture, groupsComplete, !sources.isEmpty else { return }
        let installed = installedApps().compactMap { app in group(for: app).map { (group: $0, version: app.version) } }
        guard !installed.isEmpty else { return }
        let peeked = peeked, later = peekLater
        lookingInside = true
        Task {
            let due = await Task.detached(priority: .utility) {
                var due: [(key: String, url: URL)] = []
                for app in installed {
                    for build in app.group.worthLookingInside(from: app.version) {
                        let key = Self.peekKey(build)
                        if peeked[key] == nil, !later.contains(key), !due.contains(where: { $0.key == key }) { due.append((key, build.downloadURL)) }
                    }
                }
                return due
            }.value
            await look(at: due)
            lookingInside = false
        }
    }

    private func look(at due: [(key: String, url: URL)]) async {
        guard !due.isEmpty else { return }
        var found: [String: PeekedFiles] = [:]
        await withTaskGroup(of: (String, PeekedFiles?).self) { group in
            var next = 0
            func start(_ item: (key: String, url: URL)) -> @Sendable () async -> (String, PeekedFiles?) {
                { (item.key, await SourcePeek.look(at: item.url, fetch: SourcePeek.live)) }
            }
            while next < min(3, due.count) { group.addTask(operation: start(due[next])); next += 1 }
            while let (key, files) = await group.next() {
                if let files { found[key] = files } else { peekLater.insert(key) }
                if next < due.count { group.addTask(operation: start(due[next])); next += 1 }
            }
        }
        guard !found.isEmpty else { return }
        // Files no source lists any more are forgotten here, once every source has been read.
        await restoreSources()
        let all = peeked.merging(found) { $1 }, builds = sourceBuilds
        peeked = await Task.detached(priority: .utility) {
            let listed = Set(builds.values.joined().map(Self.peekKey))
            let kept = all.filter { listed.contains($0.key) }
            Disk.save(kept, "peeked.json", in: .caches)
            return kept
        }.value
        regroup()
    }

    /// One file: a source can put a new one at the same address.
    nonisolated static func peekKey(_ build: CatalogueBuild) -> String {
        "\(build.downloadURL.absoluteString)|\(build.version)|\(build.size ?? 0)"
    }

    // MARK: Adding and removing

    /// Loads what someone pasted, so they can see it before adding it. `progress` is how many bytes we have so far.
    func checkSource(_ text: String, progress: (@MainActor @Sendable (Int) -> Void)? = nil) async -> Result<SourceCandidate, SourceProblem> {
        let url: URL
        switch SourceLink.parse(text) {
        case .success(let parsed): url = parsed
        case .failure(let problem): return .failure(problem)
        }
        if hasSource(url) { return .failure(.duplicate) }
        if sourcesFixture { return .failure(.unreachable) }   // a lens never touches the network
        let id = url.absoluteString
        switch await Self.fetch(url, id: id, stamp: SourceStamp(), progress: progress) {
        case .fresh(let parsed, let file, let stamp, let download):
            guard parsed.appCount > 0 else { return .failure(.noApps) }
            return .success(SourceCandidate(url: url, parsed: parsed, file: file, stamp: stamp, download: download))
        case .notModified, .cancelled: return .failure(.unreachable)
        case .failed(let problem): return .failure(problem)
        }
    }

    func hasSource(_ url: URL) -> Bool {
        let key = SourceLink.key(url)
        return sources.contains { SourceLink.key($0.url) == key }
    }

    /// We already have everything from this source in our store. Adding it would only show things twice, so say that.
    func gathers(_ url: URL) -> Bool {
        _ = groups.count   // observed: worked out with the groups
        return gatheredSources.contains(SourceLink.key(url))
    }

    func addSources(_ candidates: [SourceCandidate]) {
        for candidate in candidates { insert(candidate) }
        saveSources()
        regroup()
    }

    private func insert(_ candidate: SourceCandidate) {
        guard !hasSource(candidate.url) else { return }
        let parsed = candidate.parsed
        let record = SourceRecord(url: candidate.url, name: parsed.name, iconURL: parsed.iconURL, appCount: parsed.appCount,
                                  addedAt: .now, identifier: parsed.identifier, refreshedAt: .now, problem: nil,
                                  skipped: parsed.skipped.count, download: candidate.download)
        sources.append(record)
        keep(parsed, for: record.id)
        if !sourcesFixture {
            let file = candidate.file, id = record.id
            Task {
                let saved = await Task.detached(priority: .utility) { SourceCache.save(file, id) }.value
                guard let i = sources.firstIndex(where: { $0.id == id }) else { return SourceCache.remove(id) }
                guard saved, sources[i].stamp.isEmpty else { return }
                sources[i].stamp = candidate.stamp
                saveSources()
            }
        }
    }

    func removeSource(_ record: SourceRecord) {
        sources.removeAll { $0.id == record.id }
        sourceBuilds[record.id] = nil
        sourceRows[record.id] = nil
        sourcePages[record.id] = nil
        sourceSkipped[record.id] = nil
        refreshingSources.remove(record.id)
        if !sourcesFixture { SourceCache.remove(record.id) }
        saveSources()
        regroup()
    }

    private func saveSources() {
        guard !sourcesFixture else { return }
        Disk.save(sources, "sources.json")
    }

    #if DEBUG
    /// DEBUG lens: fake sources, in memory only (SourcesLens.swift).
    func applySourceFixture(_ list: [(SourceRecord, [CatalogueBuild], [SkippedApp])]) {
        sourcesFixture = true
        sourcesRead = true
        sources = list.map(\.0)
        sourceBuilds = Dictionary(list.map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
        sourceRows = sourceBuilds.mapValues(SourceParse.rows)
        sourcePages = sourceRows.mapValues { SourcePage(rows: $0, groups: groups) }
        sourceRowsVersion &+= 1
        sourceSkipped = Dictionary(list.map { ($0.0.id, $0.2) }, uniquingKeysWith: { a, _ in a })
        refreshingSources = []
        regroup()
    }
    #endif

    // MARK: Fetching

    enum SourceOutcome: Sendable {
        case fresh(ParsedSource, SourceFile, SourceStamp, download: Int64)
        /// `download`: how much it took to find out; nil when the server said so itself.
        case notModified(SourceStamp, download: Int64?)
        case failed(SourceProblem)
        /// The page that asked went away first. Says nothing about the source.
        case cancelled
    }

    /// Downloads and reads one source.
    ///
    /// `saving`: the file has to be on disk before we remember its date. If FastSign gets closed the other way round,
    /// we'd be stuck with the old file forever. `held`: lots of servers can't tell us that nothing's changed, so
    /// compare it ourselves.
    nonisolated static func fetch(_ url: URL, id: String, stamp: SourceStamp, saving: Bool = false, held: Bool = false,
                                  progress: (@MainActor @Sendable (Int) -> Void)? = nil) async -> SourceOutcome {
        let got: SourceFetch.Response
        do throws(SourceProblem) { got = try await SourceFetch.get(url, stamp: stamp, progress: progress) } catch {
            return Task.isCancelled ? .cancelled : .failed(error)
        }
        guard let file = got.file else { return .notModified(got.stamp, download: nil) }
        LaunchTiming.mark("source fetched, \(file.count >> 20) MB")
        // Adding a source is waited for; a refresh isn't.
        return await Task.detached(priority: saving ? .utility : .userInitiated) { () -> SourceOutcome in
            if held, SourceCache.load(id)?.isSame(as: file) == true { return .notModified(got.stamp, download: got.download) }
            do throws(SourceProblem) {
                let source = try SourceParse.parse(file, sourceURL: url, sourceID: id)
                LaunchTiming.mark("source read, \(source.builds.count) builds")
                let stamp = !saving || SourceCache.save(file, id) ? got.stamp : SourceStamp()
                return .fresh(source, file, stamp, download: got.download)
            } catch {
                return .failed(error)
            }
        }.value
    }
}

/// Downloads a source to a file. No cookies and no cache, we keep our own copy.
enum SourceFetch {
    struct Response: Sendable {
        var file: SourceFile?        // nil = not modified since `stamp`
        var stamp: SourceStamp
        /// What came over the network, which is often much less than the file.
        var download: Int64 = 0
    }

    /// Downloads on their way in. Anything left from the last launch goes first.
    private static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sources", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = SourceRules.requestTimeout
        config.timeoutIntervalForResource = SourceRules.totalTimeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, stamp: SourceStamp, progress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws(SourceProblem) -> Response {
        guard url.scheme?.lowercased() == "https" else { throw .notHTTPS }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: SourceRules.requestTimeout)
        request.setValue("application/json, text/plain;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        if let etag = stamp.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified = stamp.modified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        let temporary = folder.appending(path: UUID().uuidString)
        do {
            let task = session.dataTask(with: request)
            let download = SourceDownload(to: temporary, progress: progress)
            task.delegate = download
            let http = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    download.wait(continuation)
                    task.resume()
                }
            } onCancel: { task.cancel() }
            if http.statusCode == 304, !stamp.isEmpty { return Response(file: nil, stamp: stamp) }
            // The file goes when nothing holds this any more, unless it's kept (SourceCache.save).
            guard let file = SourceFile(at: temporary, temporary: true) else { throw SourceProblem.unreachable }
            return Response(file: file, stamp: SourceStamp(etag: http.value(forHTTPHeaderField: "ETag"),
                                                          modified: http.value(forHTTPHeaderField: "Last-Modified")),
                            download: task.countOfBytesReceived)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if let problem = error as? SourceProblem { throw problem }
            switch (error as? URLError)?.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: throw .offline
            case .timedOut: throw .timedOut
            case .appTransportSecurityRequiresSecureConnection: throw .notHTTPS
            default: throw .unreachable
            }
        }
    }
}

/// One download, written to disk as it comes in, on the session's one queue.
private final class SourceDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// A download can get cancelled before anyone's waiting for it. Whoever's first leaves a note for the other.
    private let end = OSAllocatedUnfairLock(initialState: End())
    private struct End {
        var waiting: CheckedContinuation<HTTPURLResponse, Error>?
        var result: Result<HTTPURLResponse, Error>?
    }
    private let url: URL
    private let progress: (@MainActor @Sendable (Int) -> Void)?
    private var file: FileHandle?
    private var written = 0
    private var told = 0
    private var problem: Error?

    init(to url: URL, progress: (@MainActor @Sendable (Int) -> Void)?) {
        self.url = url
        self.progress = progress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw SourceProblem.unreachable }
            if http.statusCode == 304 { return completionHandler(.allow) }
            guard (200..<300).contains(http.statusCode) else { throw SourceProblem.status(http.statusCode) }
            if http.expectedContentLength > Int64(SourceRules.maxBytes) { throw SourceProblem.tooBig }
            FileManager.default.createFile(atPath: url.path, contents: nil)
            file = try FileHandle(forWritingTo: url)
            completionHandler(.allow)
        } catch {
            problem = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil, let file else { return }
        do {
            written += data.count
            if written > SourceRules.maxBytes { throw SourceProblem.tooBig }
            try file.write(contentsOf: data)
        } catch {
            problem = error
            dataTask.cancel()
        }
        if let progress, written - told > 1 << 20 {
            told = written
            Task { @MainActor [written] in progress(written) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file?.close()
        let result: Result<HTTPURLResponse, Error>
        if let error = problem ?? error {
            result = .failure(error)
        } else {
            result = (task.response as? HTTPURLResponse).map { .success($0) } ?? .failure(SourceProblem.unreachable)
        }
        end.withLockUnchecked { end in
            end.result = result
            defer { end.waiting = nil }
            return end.waiting
        }?.resume(with: result)
    }

    func wait(_ continuation: CheckedContinuation<HTTPURLResponse, Error>) {
        end.withLockUnchecked { end in
            if end.result == nil { end.waiting = continuation }
            return end.result
        }.map { continuation.resume(with: $0) }
    }
}

/// The last good copy of each source. iOS can delete these, then we just get them again.
enum SourceCache {
    static var dir: URL { URL.cachesDirectory.appending(path: "sources", directoryHint: .isDirectory) }

    static func file(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(12).hexString
        return dir.appending(path: digest + ".json")
    }

    static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    /// 0 when there's none.
    static func size(_ id: String) -> Int { (try? file(id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func load(_ id: String) -> SourceFile? {
        SourceFile(at: file(id)).flatMap { $0.count <= SourceRules.maxBytes ? $0 : nil }
    }

    /// A download is moved into place, so whatever still reads the file before it can.
    static func save(_ source: SourceFile, _ id: String) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let download = source.download, rename(download.path, file(id).path) == 0 { return true }
        do { try source.data.write(to: file(id), options: .atomic) } catch { return false }
        return true
    }

    static func remove(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}
