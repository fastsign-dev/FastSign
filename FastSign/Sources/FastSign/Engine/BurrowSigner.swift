import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Signs with Burrow, which doesn't unpack anything (see Sources/Burrow).
///
/// It starts hashing when you open an app, before you tap anything. When you do tap, it goes through the same steps as
/// the normal way (SignPipeline.prepare), just on a tiny fake of the app. Then there's only the signatures left.
///
/// This never says no to an app. If Burrow doesn't want it, zsign gets it, and any error comes from there. If the
/// finished app doesn't pass its check, iOS never gets all of it.
enum BurrowSigner {
    /// Settings, Faster signing. On unless someone turned it off. No value means they never touched it.
    /// Not "dev.fastsign.fasterSigning": that one says off for people who never chose it, from when it had to be turned on.
    static let defaultsKey = "dev.fastsign.fasterSigning.on"
    static var enabled: Bool { enabled(in: .standard) }
    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }
    /// On, and not given up on since FastSign started.
    static var goesFirst: Bool { enabled && !BurrowDesk.shared.distrusted }

    /// How long to keep using a signature. iOS doesn't care about the time in it, but someone might look.
    static let reuse: TimeInterval = 600

    /// For tests: leave the same leftovers as zsign, so you can compare every byte.
    nonisolated(unsafe) static var keepSlack = false

    /// zsign's remove_watch, which deletes these from the app's root.
    static let watch = ["Watch", "WatchKit", "com.apple.WatchPlaceholder"]
    /// These never get permissions of their own, so don't wait for their old ones.
    private static let leftOut = watch + ["AppClips"]

    /// nil: leave it to the classic path. The log then says why.
    static func sign(_ input: SignPipeline.Input, report: @escaping SignPipeline.Report,
                     log: @escaping SignPipeline.Log) -> SignPipeline.Output? {
        let started = Date()
        if BurrowDesk.shared.distrusted {
            log("Burrow is off until FastSign restarts: an app it signed didn't pass its check")
            return nil
        }
        // Only keep these lines if this works out, or the log says everything twice.
        let lines = Lines()
        do {
            let output = try BurrowDesk.shared.output(for: input) { source, identity in
                try make(input, source: source, identity: identity, report: report, log: { lines.add($0) })
            }
            output.log.forEach(log)
            lines.take().forEach(log)
            log("Burrow: ready to serve in \(milliseconds(since: started)), \(String(format: "%.1f ms", output.opening * 1000)) of it getting the certificate and the IPA ready\(output.reused ? ", signed ahead" : "")")
            return output.output
        } catch {
            log("Burrow: left to the classic path after \(milliseconds(since: started)): \(error)")
            return nil
        }
    }

    static func milliseconds(since date: Date) -> String { String(format: "%.1f ms", Date().timeIntervalSince(date) * 1000) }

    fileprivate static func make(_ input: SignPipeline.Input, source: BurrowSource, identity: BurrowIdentity,
                                 report: SignPipeline.Report, log: @escaping SignPipeline.Log) throws -> SignPipeline.Output {
        let began = Date()
        try source.refuseLookalikes()
        // Nothing gets written except the fake, so we only need room for the app iOS installs.
        let need = source.unpackedBytes + source.unpackedBytes / 100 + SpacePlan.fixedHeadroom
        guard hasRoom(need, at: input.work) else { throw BurrowUnsupported(reason: "not enough free space for \(SpacePlan.format(need))") }

        let folder = input.work.appendingPathComponent("burrow-\(UUID().uuidString)", isDirectory: true)
        let clock = Date()
        let tree = try BurrowTree(source: source, folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let treeTime = milliseconds(since: clock)
        guard let app = AppInspector.findApp(in: folder) else { throw BurrowUnsupported(reason: "no app in the stand-in") }

        let planClock = Date()
        var fillTime = 0.0
        let prepared = try SignPipeline.prepare(input, app: app, log: log, beforePlan: {
            let fillClock = Date()
            try fillExecutables(app, tree: tree)
            fillTime = Date().timeIntervalSince(fillClock)
        }, mentions: { url, names in
            guard let path = place(url, in: tree) else { return TweakFixer.mentions(url, names) }
            return try tree.mentions(path, names)
        })
        let planTime = Date().timeIntervalSince(planClock) - fillTime
        for (path, xml) in prepared.entitlements {
            guard let expected = prepared.expected[path], Entitlements.equal(Entitlements.parse(String(decoding: xml, as: UTF8.self)), expected) else {
                throw BurrowUnsupported(reason: "has entitlements that don't read back as planned", file: path)
            }
        }

        report(.signing(fraction: 0))
        let signClock = Date()
        let signed = try BurrowApp(tree: tree, identity: identity, entitlements: prepared.entitlements,
                                  remove: prepared.plan.remove + watch, gone: prepared.removed, reuseSeconds: reuse,
                                  keepSlack: keepSlack, began: began)
        try compareBundles(signed.bundles, app: app)
        let info = try InfoPlistEditor.readDict(app.appendingPathComponent("Info.plist"))
        signed.startCheck()
        log("Burrow: stand-in \(treeTime), waited for hashes \(String(format: "%.1f ms", fillTime * 1000)), plan \(String(format: "%.1f ms", planTime * 1000)) (\(prepared.steps.summary)), signature plan \(milliseconds(since: signClock)) (\(signed.planNote))")
        return SignPipeline.describe(prepared, info: info, signed: .burrow(signed), sizeBytes: source.unpackedBytes,
                                     signSeconds: Date().timeIntervalSince(signClock))
    }

    /// Get the permissions each app and extension had before. They're at the end of the file.
    private static func fillExecutables(_ app: URL, tree: BurrowTree) throws {
        for item in EntitlementPlanner.nestedBundles(app: app) {
            if let top = item.relativePath.split(separator: "/").first, leftOut.contains(String(top)) { continue }
            guard let file = item.executable, let path = place(file, in: tree) else { continue }
            try tree.fill(path)
        }
    }

    /// Where a file of the stand-in really is, relative to its folder. nil outside it.
    private static func place(_ url: URL, in tree: BurrowTree) -> String? {
        func real(_ url: URL) -> String? { realpath(url.path, nil).map { path in defer { free(path) }; return String(cString: path) } }
        guard let root = real(tree.folder), let path = real(url), path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    /// Burrow's plist reader and Apple's have to agree about every bundle.
    private static func compareBundles(_ bundles: [BurrowApp.Bundle], app: URL) throws {
        for bundle in bundles {
            let dir = bundle.path == "/" ? app : app.appendingPathComponent(bundle.path, isDirectory: true)
            let info = try InfoPlistEditor.readDict(dir.appendingPathComponent("Info.plist"))
            guard info["CFBundleIdentifier"] as? String == bundle.identifier else {
                throw BurrowUnsupported(reason: "has a bundle ID two plist readers read differently", file: bundle.path)
            }
            guard let exe = info["CFBundleExecutable"] as? String else {
                throw BurrowUnsupported(reason: "has an executable name two plist readers read differently", file: bundle.path)
            }
            let path = bundle.path == "/" ? exe : bundle.path + "/" + exe
            if path == bundle.executable { continue }
            // Another name is fine for a link to the file, and for nothing else.
            guard let named = realpath(dir.appendingPathComponent(exe).path, nil) else {
                throw BurrowUnsupported(reason: "has an executable that isn't there", file: bundle.path)
            }
            defer { free(named) }
            guard let signed = realpath(app.appendingPathComponent(bundle.executable).path, nil) else {
                throw BurrowUnsupported(reason: "isn't there", file: bundle.executable)
            }
            defer { free(signed) }
            guard strcmp(named, signed) == 0 else {
                throw BurrowUnsupported(reason: "has an executable name two plist readers read differently", file: bundle.path)
            }
        }
    }

    /// statvfs is instant. iOS also counts space it could free up, but takes ages to work that out, so only ask if we
    /// have to.
    private static func hasRoom(_ bytes: Int64, at url: URL) -> Bool {
        var info = statvfs()
        if statvfs(url.path, &info) == 0, Double(info.f_bavail) * Double(info.f_frsize) >= Double(bytes) { return true }
        guard let free = SignPipeline.freeSpace(url) else { return true }
        return free >= bytes
    }
}

/// Things we do before you tap: hash the app you're looking at, and sign it with what you've picked.
final class BurrowDesk: @unchecked Sendable {
    static let shared = BurrowDesk()

    /// The file as it was opened. Another file at the same path is another app.
    struct Stamp: Hashable {
        var path: String, size: Int64, inode: UInt64, seconds: Int, nanos: Int

        init?(_ url: URL) {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            path = url.path; size = Int64(st.st_size); inode = UInt64(st.st_ino)
            #if canImport(Glibc)
            seconds = Int(st.st_mtim.tv_sec); nanos = Int(st.st_mtim.tv_nsec)
            #else
            seconds = Int(st.st_mtimespec.tv_sec); nanos = Int(st.st_mtimespec.tv_nsec)
            #endif
        }
    }

    /// Everything the signed app depends on. Two inputs with equal keys give the same app.
    private struct Key: Equatable {
        var ipa: Stamp, p12: Stamp, profile: Data, options: SignOptions, checkScheme: String?, icon: URL?, tweaks: [TweakPackage.Source]
        var ledger: AppGroupLedger, whole: Set<String>, selfUpdate: SelfUpdate.Target?, elleKit: URL?

        init?(_ input: SignPipeline.Input) {
            guard let ipa = Stamp(input.ipa), let p12 = Stamp(input.p12) else { return nil }
            self.ipa = ipa; self.p12 = p12
            profile = input.profile.raw
            options = input.options
            options.expectedSHA256 = nil
            checkScheme = input.checkScheme; icon = input.icon; tweaks = input.tweaks
            ledger = input.groupLedger; whole = input.whole; selfUpdate = input.selfUpdate
            elleKit = input.elleKit
        }
    }

    private struct Ready { var key: Key, output: SignPipeline.Output, log: [String], made: Date }

    private let lock = NSCondition()
    private var source: (stamp: Stamp, source: BurrowSource)?
    private var identity: (stamp: Stamp, profile: Data, identity: BurrowIdentity)?
    private var ready: Ready?
    private var making: Key?
    private var wanted = 0
    private var opening = false
    private var dropped = 0         // counts clear and close, so what was being opened meanwhile isn't kept
    private var failedCheck = false

    /// One app failed its check, so there's a bug. Don't sign anything this way until FastSign restarts.
    var distrusted: Bool { lock.lock(); defer { lock.unlock() }; return failedCheck }
    func distrust() { lock.lock(); failedCheck = true; ready = nil; lock.unlock() }

    /// How much of the open app is hashed, which is most of the work. nil if there's no app open.
    var hashed: Double? { lock.withLock { source?.source }?.hashed }

    /// Frees the opened app and the key, for low memory.
    func clear() {
        lock.lock()
        source = nil; ready = nil; identity = nil
        wanted += 1; dropped += 1
        lock.unlock()
    }

    /// Lets go of an IPA that is about to be deleted, or its space wouldn't be freed.
    func close(_ ipa: URL) {
        lock.lock()
        if opening || source?.stamp.path == ipa.path { source = nil; ready = nil; wanted += 1; dropped += 1 }
        lock.unlock()
    }

    /// Opens the IPA, or gives the one that is open, and starts hashing it.
    @discardableResult
    func open(_ ipa: URL, identity: BurrowIdentity? = nil) throws -> BurrowSource {
        guard let stamp = Stamp(ipa) else { throw BurrowUnsupported(reason: "can't be read", file: ipa.lastPathComponent) }
        lock.lock(); defer { lock.unlock() }
        while opening { lock.wait() }
        if let source, source.stamp == stamp { return source.source }
        source = nil; ready = nil
        // Not under the lock: the main thread takes it to let go of things.
        opening = true
        let turn = dropped
        lock.unlock()
        let new = Result { try BurrowSource(ipa: ipa, identity: identity) }
        lock.lock()
        opening = false
        lock.broadcast()
        let opened = try new.get()
        if turn == dropped { source = (stamp, opened) }
        return opened
    }

    private func identity(_ input: SignPipeline.Input) throws -> BurrowIdentity {
        guard let stamp = Stamp(input.p12) else { throw BurrowUnsupported(reason: "no certificate file") }
        lock.lock()
        let kept = identity, turn = dropped
        lock.unlock()
        if let kept, kept.stamp == stamp, kept.profile == input.profile.raw { return kept.identity }
        let new = try BurrowIdentity(p12: input.p12, password: input.password, profile: input.profileURL)
        lock.lock(); defer { lock.unlock() }
        if turn == dropped { identity = (stamp, input.profile.raw, new) }
        return new
    }

    /// The app signed ahead when the options are still the same, else signed now by `make`.
    fileprivate func output(for input: SignPipeline.Input, make: (BurrowSource, BurrowIdentity) throws -> SignPipeline.Output)
        throws -> (output: SignPipeline.Output, log: [String], reused: Bool, opening: Double) {
        let clock = Date()
        let identity = try identity(input)
        let source = try open(input.ipa, identity: identity)
        let opening = Date().timeIntervalSince(clock)
        if let key = Key(input) {
            lock.lock()
            while making == key { lock.wait() }
            let ready = ready, failed = failedCheck
            lock.unlock()
            if failed { throw BurrowUnsupported(reason: "an app signed this way didn't pass its check") }
            if let ready, ready.key == key, usable(ready) { return (ready.output, ready.log, true, opening) }
        }
        return (try make(source, identity), [], false, opening)
    }

    private func usable(_ ready: Ready) -> Bool {
        let age = Date().timeIntervalSince(ready.made)
        guard age >= 0, age < BurrowSigner.reuse, case .burrow(let app) = ready.output.signed else { return false }
        switch app.checked {
        case .failed, .damaged: return false
        case .running, .passed: return true
        }
    }

    /// Signs it with these options, so there's nothing left to do when you tap. Takes a while. Only the last call
    /// counts, older ones give up.
    func signAhead(_ input: SignPipeline.Input) {
        guard input.burrow, !distrusted, let key = Key(input) else { return }
        lock.lock()
        wanted += 1
        let turn = wanted
        lock.unlock()
        guard let identity = try? identity(input), let source = try? open(input.ipa, identity: identity) else { return }
        // Hash everything first. Planning needs some of it anyway, and a tap shouldn't have to wait for this.
        guard (try? source.waitUntilHashed()) != nil else { return }
        lock.lock()
        // An older one that is being signed ends first, or this one would be dropped for it.
        while making != nil, turn == wanted { lock.wait() }
        guard turn == wanted, making == nil, self.source?.source === source, ready?.key != key || !(ready.map(usable) ?? false) else { lock.unlock(); return }
        making = key
        lock.unlock()
        let lines = Lines()
        let output = try? BurrowSigner.make(input, source: source, identity: identity, report: { _ in }, log: { lines.add($0) })
        lock.lock()
        making = nil
        if let output, turn == wanted, self.source?.source === source { ready = Ready(key: key, output: output, log: lines.all, made: Date()) }
        lock.broadcast()
        lock.unlock()
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
    func take() -> [String] { lock.withLock { defer { lines = [] }; return lines } }
}
