import CryptoKit
import Foundation
import UIKit

/// Downloads one file, even while FastSign is in the background. Picks up where it left off up to twice. On some phones
/// iOS downloads the file and then can't give it to us, every single time. In that case we download it ourselves
/// (HandoverMemory).
final class Downloader: @unchecked Sendable {
    enum DownloadError: Error { case http(Int), cancelled }

    let destination: URL
    let title: String
    private let progress: @Sendable (Int64, Int64?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var cancelled = false
    private let lock = NSLock()

    /// `title` names the app in a notification if FastSign was closed while this ran.
    init(destination: URL, title: String = "", progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.title = title
        self.progress = progress
    }

    func run(_ url: URL) async throws -> URL {
        // Maybe it's already finished while FastSign was closed, or it's still going.
        if await BackgroundDownloads.shared.takeFinished(url, to: destination) {
            let size = BackgroundDownloads.size(destination)
            progress(size, size)
            return destination
        }
        if Self.inProcess { return try await direct(url) }
        var attempt = 0
        var orphan = await BackgroundDownloads.shared.orphan(for: url)
        while true {
            do {
                let adopting = orphan
                orphan = nil
                let file = try await withTaskCancellationHandler {
                    try await once(url, adopting: adopting)
                } onCancel: { self.cancel() }
                Self.handover = nil
                return file
            } catch {
                // iOS has the whole file but can't write it to our folder, and there's nothing to resume. We can write
                // there ourselves.
                if (error as? URLError)?.code == .cannotCreateFile, !Task.isCancelled, !lock.withLock({ cancelled }) {
                    FSLog.engine.notice("Download: iOS couldn't hand the file over; downloading it inside FastSign")
                    var memory = Self.handover ?? HandoverMemory(system: Self.system)
                    memory.failed(on: Self.system)
                    Self.handover = memory
                    await Self.untilUnlocked()
                    return try await direct(url)
                }
                attempt += 1
                let canResume = lock.withLock { resumeData != nil && !cancelled }
                if Task.isCancelled || !canResume || attempt > 2 { throw error }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Downloads on this install skip the background session (see `run`).
    static var inProcess: Bool { handover?.skipsBackground(on: system) == true }

    private static let system = "\(ProcessInfo.processInfo.operatingSystemVersionString), \(SelfUpdateLive.runningVersion)"

    private static var handover: HandoverMemory? {
        get { UserDefaults.standard.data(forKey: "downloads.handover").flatMap { try? JSONDecoder().decode(HandoverMemory.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "downloads.handover") }
    }

    /// Downloads inside FastSign itself. In the background it only runs as long as we do. Picks up where it left off up
    /// to twice, like the other one.
    private func direct(_ url: URL) async throws -> URL {
        var attempt = 0
        var resume: Data?
        while true {
            do {
                return try await DirectDownload(destination: destination, progress: progress).run(url, resuming: resume)
            } catch {
                attempt += 1
                resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                if Task.isCancelled || lock.withLock({ cancelled }) || resume == nil || attempt > 2 { throw error }
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { throw error }
            }
        }
    }

    @MainActor private static func untilUnlocked() async {
        guard !UIApplication.shared.isProtectedDataAvailable else { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification) {
            return
        }
    }

    func cancel() {
        let running = lock.withLock { cancelled = true; return task }
        running?.cancel()
    }

    private func once(_ url: URL, adopting: URLSessionDownloadTask?) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session: URLSession = BackgroundDownloads.shared.session
            lock.lock()
            self.continuation = continuation
            let download: URLSessionDownloadTask
            if let adopting { download = adopting }
            else if let resumeData { download = session.downloadTask(withResumeData: resumeData) }
            else { download = session.downloadTask(with: url) }
            resumeData = nil
            task = download
            let isCancelled = cancelled
            lock.unlock()
            if isCancelled { finish(.failure(DownloadError.cancelled)); return }
            BackgroundDownloads.shared.attach(self, to: download)
            if download.state == .suspended { download.resume() }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }

    // Called by BackgroundDownloads on its delegate queue.

    fileprivate func didWrite(_ got: Int64, _ total: Int64?) { progress(got, total) }

    fileprivate func didComplete(_ error: Error?, moveError: Error?) {
        if let error {
            lock.withLock { resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
            finish(.failure(error))
        } else if let moveError {
            finish(.failure(moveError))
        } else {
            finish(.success(destination))
        }
    }
}

/// One download in FastSign's own process, on a session of its own so progress arrives.
private final class DirectDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var moveError: Error?
    private let lock = NSLock()

    init(destination: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL, resuming data: Data?) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = data.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let problem: Error?
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            problem = Downloader.DownloadError.http(http.statusCode)
        } else {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                problem = DownloadCheck.problem(fileSize: BackgroundDownloads.size(destination), response: downloadTask.response)
                if problem != nil { try? FileManager.default.removeItem(at: destination) }
            } catch { problem = error }
        }
        lock.withLock { moveError = problem }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiting, moved) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, Error?) in
            defer { continuation = nil }
            return (continuation, moveError)
        }
        if let failure = error ?? moved { waiting?.resume(throwing: failure) } else { waiting?.resume(returning: destination) }
    }
}

/// Our one background session. iOS keeps downloading while we're suspended, and wakes us when it's done. If nobody's
/// waiting for it any more, it stays in Caches/Downloads for a day.
final class BackgroundDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundDownloads()

    private(set) var session: URLSession!
    private let lock = NSLock()
    private var waiting: [Int: Downloader] = [:]           // by task identifier
    private var moveErrors: [Int: Error] = [:]
    private var eventsDone: (() -> Void)?
    private var eventsFinishedEarly = false
    /// Called when a download finishes but the Get it was for is gone.
    var orphanFinished: (@MainActor @Sendable (_ title: String) -> Void)?

    static var identifier: String { (Bundle.main.bundleIdentifier ?? "dev.fastsign.app") + ".downloads" }

    static var finishedDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false          // started from a tap: run now, not when iOS finds it convenient
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        DispatchQueue.global(qos: .utility).async { Self.pruneFinished() }
    }

    /// Connect again, and iOS tells us about everything that finished while we were closed.
    func reconnect() { _ = session }

    /// From `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleEvents(_ identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.identifier else { completion(); return }
        // The events may already have been delivered (the session reconnects at launch).
        let alreadyDone = lock.withLock { () -> Bool in
            if eventsFinishedEarly { eventsFinishedEarly = false; return true }
            eventsDone = completion
            return false
        }
        if alreadyDone { completion() }
    }

    func attach(_ downloader: Downloader, to task: URLSessionDownloadTask) {
        task.taskDescription = Self.describe(destination: downloader.destination, title: downloader.title)
        lock.withLock { waiting[task.taskIdentifier] = downloader }
    }

    /// A download from last time that's still going, with nobody waiting for it.
    func orphan(for url: URL) async -> URLSessionDownloadTask? {
        let tasks = await session.allTasks
        let owned = lock.withLock { Set(waiting.keys) }
        return tasks.compactMap { $0 as? URLSessionDownloadTask }.first {
            !owned.contains($0.taskIdentifier) && ($0.state == .running || $0.state == .suspended)
                && ($0.originalRequest?.url == url || $0.currentRequest?.url == url)
        }
    }

    /// Moves a finished download to `destination`. false if there isn't one, or if the server has a different file by
    /// now.
    func takeFinished(_ url: URL, to destination: URL) async -> Bool {
        let finished = Self.finishedFile(for: url)
        guard FileManager.default.fileExists(atPath: finished.path) else { return false }
        let side = Self.validatorsFile(for: finished)
        let modified = (try? finished.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let saved = (try? Data(contentsOf: side)).flatMap { try? JSONDecoder().decode(DownloadCheck.Validators.self, from: $0) }
            ?? DownloadCheck.Validators(savedAt: modified ?? .distantPast)
        var current: DownloadCheck.Validators?
        if saved.comparable {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "HEAD"
            current = DownloadCheck.answer((try? await URLSession.shared.data(for: req))?.1)
        } else {
            current = DownloadCheck.Validators()   // nothing to ask: age decides
        }
        try? FileManager.default.removeItem(at: side)
        guard DownloadCheck.reuse(saved: saved, now: current) else {
            try? FileManager.default.removeItem(at: finished)
            return false
        }
        try? FileManager.default.removeItem(at: destination)
        return (try? FileManager.default.moveItem(at: finished, to: destination)) != nil
    }

    static func validatorsFile(for finished: URL) -> URL { finished.deletingPathExtension().appendingPathExtension("json") }

    // MARK: Delegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let downloader = lock.withLock { waiting[downloadTask.taskIdentifier] }
        downloader?.didWrite(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is deleted when this returns, so it moves now.
        let id = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            lock.withLock { moveErrors[id] = Downloader.DownloadError.http(http.statusCode) }
            return
        }
        let downloader = lock.withLock { waiting[id] }
        let destination: URL
        if let downloader { destination = downloader.destination }
        else if let url = downloadTask.originalRequest?.url {
            destination = Self.finishedFile(for: url)
            try? FileManager.default.createDirectory(at: Self.finishedDir, withIntermediateDirectories: true)
        } else { return }
        #if DEBUG
        // `-FSFailHandover YES`: behave as if iOS couldn't hand the file over.
        if UserDefaults.standard.bool(forKey: "FSFailHandover") {
            lock.withLock { moveErrors[id] = URLError(.cannotCreateFile) }
            return
        }
        #endif
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            // Shorter than the server said is a failed download, never a damaged app.
            if let short = DownloadCheck.problem(fileSize: Self.size(destination), response: downloadTask.response) {
                try? FileManager.default.removeItem(at: destination)
                lock.withLock { moveErrors[id] = short }
            } else if downloader == nil, let data = try? JSONEncoder().encode(DownloadCheck.Validators(downloadTask.response)) {
                try? data.write(to: Self.validatorsFile(for: destination))   // what the server said this file was
            }
        } catch {
            lock.withLock { moveErrors[id] = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let (downloader, moveError) = lock.withLock { (waiting.removeValue(forKey: id), moveErrors.removeValue(forKey: id)) }
        if let downloader {
            downloader.didComplete(error, moveError: moveError)
        } else if error == nil, moveError == nil {
            let title = Self.title(from: task.taskDescription)
            if let orphanFinished { Task { @MainActor in orphanFinished(title) } }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { eventsDone = nil }
            if eventsDone == nil { eventsFinishedEarly = true }
            return eventsDone
        }
        if let done { DispatchQueue.main.async { done() } }
    }

    // MARK: Helpers

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func finishedFile(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).hexString
        return finishedDir.appendingPathComponent("\(hash).ipa")
    }

    private static func describe(destination: URL, title: String) -> String {
        let fields = ["t": title, "d": destination.path]
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func title(from description: String?) -> String {
        guard let data = description?.data(using: .utf8),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return "" }
        return fields["t"] ?? ""
    }

    /// Finished orphans older than a day go.
    private static func pruneFinished() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: finishedDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < Date().addingTimeInterval(-86_400) { try? fm.removeItem(at: item) }
        }
    }
}
