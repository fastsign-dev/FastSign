import Foundation

/// Unzip, plan, sign, check, zip. Burrow has a go first and doesn't need most of this. What's in here is for everything
/// it doesn't want.
enum SignPipeline {
    struct Input: Sendable {
        var ipa: URL
        var deleteIPAAfterUnzip: Bool
        var work: URL
        var certificate: Certificate
        var p12: URL
        var password: String
        var profileURL: URL
        var profile: ProvisioningProfile
        var options: SignOptions
        var checkScheme: String?
        /// The picked icon's CustomIcon folder, nil = the app's own.
        var icon: URL? = nil
        /// Someone's own tweaks to put in.
        var tweaks: [TweakPackage.Source] = []
        /// App Groups already handed out on this device; the plan adds this app's.
        var groupLedger = AppGroupLedger()
        /// The apps that keep their whole App ID (InstallLedger.whole).
        var whole: Set<String> = []
        /// Set when we're signing a newer FastSign. nil for every other app.
        var selfUpdate: SelfUpdate.Target? = nil
        /// ElleKit, for tweaks that need Cydia Substrate.
        var elleKit: URL? = TweakFixer.bundledElleKit()
        /// Try Burrow first. Whatever it leaves alone is signed the classic way.
        var burrow = BurrowSigner.enabled
        /// Told when the classic way begins.
        var onClassic: (@Sendable () -> Void)? = nil
    }

    /// The signed app. Either a zip, a folder that we serve as a zip, or Burrow's IPA that isn't even finished yet.
    enum Signed: Sendable { case zip(URL), folder(URL), burrow(BurrowApp) }

    struct Output: Sendable {
        var signed: Signed
        var signedIPA: URL? { if case .zip(let url) = signed { return url } else { return nil } }
        var bundleID: String
        var version: String          // CFBundleShortVersionString
        var build: String            // CFBundleVersion
        var name: String
        var sizeBytes: Int64   // roughly what iOS writes: the zip, or for Burrow the unpacked app
        var signSeconds: Double
        /// How many files the app's own seal lists.
        var files = 0
        /// One-line notes for the user, such as encrypted extensions removed. Calm news, not errors.
        var notes: [String] = []
        /// The libraries the app came with (TweakLine.names).
        var inside: [String] = []
        /// The ledger with this app's App Groups recorded, for the caller to save.
        var groupLedger = AppGroupLedger()
        /// Permissions that might get it turned down, even though the profile has them.
        var riskyEntitlements: [String] = []
    }

    typealias Report = @Sendable (InstallStage) -> Void
    typealias Log = @Sendable (String) -> Void

    private static func fail(_ title: String, _ reason: String, _ action: String?, _ detail: String = "") -> InstallFailure {
        InstallFailure(title: title, reason: reason, action: action, log: detail)
    }

    /// The disk is full. Don't call that "damaged" or tell people to try again.
    private static func outOfSpace(_ doing: String, _ space: SpacePlan, _ work: URL, _ error: ZSignFailure) -> InstallFailure {
        let free = freeSpace(work).map { " \(SpacePlan.format($0)) is free now." } ?? ""
        return fail("Not enough space", "The device ran out of storage while FastSign was \(doing) the app. It needs about \(SpacePlan.format(space.needFree(onDisk: space.ipa))) free.\(free)",
                    "Free up space", error.description)
    }

    static func run(_ input: Input, report: @escaping Report, log: @escaping Log) throws -> Output {
        if input.burrow {
            report(.preparing)
            let there = FileManager.default.fileExists(atPath: input.work.path)
            if let output = BurrowSigner.sign(input, report: report, log: log) { return output }
            // They cancelled and the folder's gone. If we carry on, the normal way would unpack it all over again.
            if there, !FileManager.default.fileExists(atPath: input.work.path) {
                throw fail("Signing failed", "Something unexpected went wrong.", "Try Again", "the work folder is gone")
            }
            // We're counting on the space from deleting the IPA, but there won't be any as long as it's open.
            if input.deleteIPAAfterUnzip { BurrowDesk.shared.close(input.ipa) }
        }
        return try classic(input, report: report, log: log)
    }

    /// Everything decided and edited before the signature: the same steps for both signers.
    struct Prepared {
        var plan: SigningPlan
        var notes: [String]
        var inside: [String]
        var entitlements: [String: Data]             // bundle path relative to the app ("/" = the app) -> plist
        var expected: [String: [String: Any]]        // the same as dictionaries
        var removed: [String]                        // folders BundleHygiene deleted
        var steps: Steps                             // where the time went, `beforePlan` left out
    }

    /// How long one step after another took, for the log.
    struct Steps {
        private var last = Date()
        private var taken: [(name: String, seconds: Double)] = []
        /// The time since the last mark belongs to `name`, or to nothing.
        mutating func mark(_ name: String?) {
            let now = Date()
            if let name { taken.append((name, now.timeIntervalSince(last))) }
            last = now
        }
        /// "clean-up 12, code 8", in ms.
        var summary: String { taken.map { "\($0.name) \(String(format: "%.0f", $0.seconds * 1000))" }.joined(separator: ", ") }
    }

    static func classic(_ input: Input, report: @escaping Report, log: @escaping Log) throws -> Output {
        input.onClassic?()
        let fm = FileManager.default
        let root = input.work.appendingPathComponent("root", isDirectory: true)
        let entitlementsDir = input.work.appendingPathComponent("entitlements", isDirectory: true)
        let outDir = input.work.appendingPathComponent("out", isDirectory: true)
        for dir in [entitlementsDir, outDir] {
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
                throw fail("Couldn't prepare the app", "FastSign couldn't make its work folder. Your storage may be full.", "Free up space",
                           "\(dir.path): \(error)")
            }
        }

        // Space: every stage's peak from the central directory; the IPA is already on disk.
        let space: SpacePlan
        do { space = try SpacePlan.measure(ipa: input.ipa, keepsIPA: !input.deleteIPAAfterUnzip) } catch {
            throw fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", "\(input.ipa.path): \(error)")
        }
        log("Space plan: IPA \(SpacePlan.format(space.ipa)), unpacked \(SpacePlan.format(space.unpacked)), peak \(SpacePlan.format(space.peak))")
        if let free = freeSpace(input.work), free < space.needFree(onDisk: space.ipa) {
            throw fail("Not enough space", space.shortfallMessage(free: free, onDisk: space.ipa), "Free up space")
        }

        report(.preparing)
        let app = try unpack(input, to: root, space: space, log: log)
        let prepared = try prepare(input, app: app, log: log)
        let plan = prepared.plan
        var entitlementFiles: [String: URL] = [:]
        for (index, bundle) in plan.bundles.enumerated() {
            let url = entitlementsDir.appendingPathComponent("\(index).plist")
            do { try prepared.entitlements[bundle.relativePath]?.write(to: url) } catch {
                let name = bundle.relativePath == "/" ? "the app" : bundle.relativePath
                throw fail("Signing failed", "Writing the entitlements for \(name) failed. Your storage may be full.", "Free up space", "\(error)")
            }
            entitlementFiles[bundle.relativePath] = url
        }

        let signStart = Date()
        try sign(input, app: app, root: root, plan: plan, entitlements: entitlementFiles, space: space, report: report, log: log)
        let signSeconds = Date().timeIntervalSince(signStart)
        log("Signed in \(String(format: "%.1f", signSeconds)) s")

        report(.verifying)
        let verifyStart = Date()
        let files = try verify(app: app, expected: prepared.expected, profile: input.profile, log: log)
        log("Verified in \(String(format: "%.1f", Date().timeIntervalSince(verifyStart))) s")

        let info: [String: Any]
        do {
            let data = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
            info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
        } catch {
            throw fail("Signature check failed", "The signed app's Info.plist can't be read.", "Try Again", "\(error)")
        }
        func output(_ signed: Signed, sizeBytes: Int64) -> Output {
            var output = describe(prepared, info: info, signed: signed, sizeBytes: sizeBytes, signSeconds: signSeconds)
            output.files = files
            return output
        }
        if space.virtualZip {
            log("Virtual zip: serving the signed folder, no zip written")
            return output(.folder(root), sizeBytes: space.zipped)
        }
        let out = outDir.appendingPathComponent("app.ipa")
        let size = try pack(root, to: out, input: input, space: space, log: log)
        return output(.zip(out), sizeBytes: size)
    }

    /// Unzips the IPA into `root` and finds the app in it.
    private static func unpack(_ input: Input, to root: URL, space: SpacePlan, log: Log) throws -> URL {
        let start = Date()
        do { try ZS.unzip(input.ipa, to: root, ipa: true) } catch let error as ZSignFailure {
            if error.noSpace { throw outOfSpace("unpacking", space, input.work, error) }
            // A zip-slip entry or the same file twice is refused for what it is, not as a bad download.
            if error.reason.contains("unsafe path") {
                throw fail("This IPA isn't safe to open", "It contains a file that would be written outside the app, so FastSign won't unpack it.",
                           "Choose another file", error.description)
            }
            if error.reason.contains("this file twice") {
                throw fail("Couldn't open the app", "The IPA contains the same file twice, so there's no way to tell which one is right.",
                           "Choose another file", error.description)
            }
            throw fail("Couldn't open the app", "The IPA is damaged or incomplete.", "Download it again", error.description)
        }
        if input.deleteIPAAfterUnzip {
            do { try FileManager.default.removeItem(at: input.ipa) } catch { log("Couldn't delete the IPA after unzipping (\(input.ipa.lastPathComponent)): \(error)") }
        }
        log("Unzipped in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        guard let app = AppInspector.findApp(in: root) else {
            throw fail("Couldn't open the app", "There's no app inside this IPA.", "Choose another file")
        }
        return app
    }

    /// Every bundle, inside out, with zsign.
    private static func sign(_ input: Input, app: URL, root: URL, plan: SigningPlan, entitlements: [String: URL], space: SpacePlan,
                             report: @escaping Report, log: @escaping Log) throws {
        report(.signing(fraction: 0))
        let bundleCount = max(1, codeBundles(app).count)
        let counter = Counter()
        do {
            try ZS.sign(.init(
                appFolder: root,
                p12: input.p12,
                password: input.password,
                profile: input.profileURL,
                defaultEntitlements: entitlements["/"],
                entitlements: entitlements,
                removeBundles: plan.remove,
                removeWatch: true,
                strict: true
            ), log: { level, message in
                if message.contains("SignFolder:") {
                    let signed = counter.increment()
                    report(.signing(fraction: min(0.99, Double(signed) / Double(bundleCount))))
                }
                if level <= 2 { log((level == 1 ? "zsign error: " : "zsign: ") + message) }
            })
        } catch let error as ZSignFailure {
            if error.noSpace { throw outOfSpace("signing", space, input.work, error) }
            if error.reason.contains("p12") || error.reason.contains("private key") {
                throw fail("Certificate didn't open", "The certificate's password doesn't unlock its private key. Remove the certificate and add it again with the right password.",
                           nil, error.description)
            }
            throw fail("Signing failed", error.file.isEmpty ? error.reason : "\(error.reason) File: \(error.file).", "Try Again", error.description)
        }
    }

    /// Zips the signed app without compressing it, and deletes the folder. Returns the zip's size.
    private static func pack(_ root: URL, to out: URL, input: Input, space: SpacePlan, log: Log) throws -> Int64 {
        let fm = FileManager.default
        if let free = freeSpace(input.work), free < space.needBeforePackaging {
            throw fail("Not enough space", "Packaging the signed app needs about \(SpacePlan.format(space.needBeforePackaging)) free and \(SpacePlan.format(free)) is free: free up \(SpacePlan.format(space.needBeforePackaging - free)) more.", "Free up space")
        }
        do { try ZS.zip(folder: root, to: out, level: 0) } catch let error as ZSignFailure {
            if error.noSpace { throw outOfSpace("packaging", space, input.work, error) }
            let free = freeSpace(input.work).map { " \(SpacePlan.format($0)) is free." } ?? ""
            throw fail("Couldn't package the app", "Writing the signed app failed. It needs about \(SpacePlan.format(space.needBeforePackaging)) free.\(free)", "Free up space", error.description)
        }
        do { try fm.removeItem(at: root) } catch { log("Couldn't delete the unpacked copy: \(error)") }
        do { return (try fm.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.int64Value ?? 0 } catch {
            throw fail("Couldn't package the app", "The signed app wasn't written.", "Try Again", "\(error)")
        }
    }

    /// Does everything to the unpacked app that has to happen before signing. `beforePlan` runs once the broken bundles
    /// are gone.
    static func prepare(_ input: Input, app: URL, log: @escaping Log, beforePlan: () throws -> Void = {},
                        mentions: (URL, [String]) throws -> Bool = TweakFixer.mentions) throws -> Prepared {
        var steps = Steps()
        // Get rid of what zsign can't sign, before anything else looks at it.
        let hygiene = try BundleHygiene.clean(app: app)
        hygiene.log.forEach(log)
        var notes = hygiene.notes
        steps.mark("clean-up")
        let facts: AppInspector.SigningFacts
        do { facts = try AppInspector.signingFacts(app: app) } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? "FastSign couldn't read the app inside this IPA."
            throw fail("Couldn't open the app", reason, "Choose another file", "\(error)")
        }

        var options = input.options
        // If this is FastSign itself, it has to be newer (or the Stable you're going back to), and nothing gets
        // customised.
        if let target = input.selfUpdate {
            let info = (try? InfoPlistEditor.readDict(app.appendingPathComponent("Info.plist"))) ?? [:]
            if let refusal = SelfUpdate.refusal(info: info, target: target) {
                throw fail(refusal.title, refusal.reason, nil, "self-update: \(facts.bundleID) \(facts.version) (\(facts.build))")
            }
            options = SelfUpdate.signOptions(options, target: target)
            log("Self-update: FastSign \(facts.version) (\(facts.build)) over \(target.running) as \(target.bundleID)")
        }
        let encryptedParts = facts.encryptedParts
        let points = EncryptedCode.extensionPoints(app: app, encryptedParts: encryptedParts)
        let removeEncrypted = EncryptedCode.removal(encryptedParts: encryptedParts, points: points)?.bundles ?? []
        if !removeEncrypted.isEmpty { log("Still encrypted from the App Store: " + encryptedParts.joined(separator: ", ")) }
        if let warning = EncryptedCode.warning(encryptedParts: encryptedParts) {
            notes.append(warning)
            log("Encrypted code in the app itself: " + encryptedParts.filter { EncryptedCode.extensionBundle(of: $0) == nil }.joined(separator: ", "))
        }

        steps.mark("code")
        try beforePlan()
        steps.mark(nil)

        let opensGroup = try input.selfUpdate == nil && EntitlementPlanner.opensGroup(app: app, mentions: mentions)
        func planned() -> SigningPlan {
            EntitlementPlanner.plan(app: app, profile: input.profile, options: options, ledger: input.groupLedger,
                                    fillMissing: input.selfUpdate == nil, opensGroup: opensGroup, whole: input.whole)
        }
        var plan = planned()
        // Watch apps and App Clips go anyway. If there are other encrypted extensions, take those out too, plan again
        // and tell people.
        let extra = EncryptedCode.keptBy(planRemoving: plan.remove, removeEncrypted)
        if !extra.isEmpty {
            options.removeExtensions += extra
            plan = planned()
            let note = EncryptedCode.removalNote(bundles: extra, points: points)
            notes.append(note)
            log(note)
        }
        if let kept = EncryptedCode.keptBy(planRemoving: plan.remove, removeEncrypted).first {
            throw fail("Signing failed", "FastSign couldn't remove an encrypted extension.", "Try Again", "still planned: \(kept)")
        }
        if let target = input.selfUpdate { SelfUpdate.pinEntitlements(&plan, target: target, profile: input.profile) }
        plan.log.forEach(log)
        if let icon = input.icon, !CustomIcon.isComplete(icon) {
            throw fail("Couldn't prepare the app", "The new icon is missing. Choose it again in Customise.", "Customise", icon.path)
        }
        steps.mark("entitlements")
        do {
            try InfoPlistEditor.apply(app: app, options: options, plan: plan, checkScheme: input.checkScheme, icon: input.icon,
                                      selfUpdate: input.selfUpdate).forEach(log)
            try BundleHygiene.fillVersions(app: app, remove: plan.remove).forEach(log)
            try BundleHygiene.replaceProfiles(app: app, remove: plan.remove, profile: input.profile.raw).forEach(log)
        } catch let error as InfoPlistEditor.Failure {
            throw fail("Couldn't prepare the app", "\(error.reason): \(error.file).", "Try Again", error.description)
        }
        steps.mark("plists")
        // Your tweaks, then tweak load paths, arm64e.old and missing jailbreak libraries, before anything is signed.
        let added = try input.selfUpdate == nil ? TweakPackage.add(input.tweaks, to: app) : TweakPackage.Added()
        added.log.forEach(log)
        let yours = Set(added.files.map { app.appendingPathComponent($0).path })
        let tweaks = try TweakFixer.run(app: app, remove: plan.remove, elleKit: input.elleKit, yours: added.files) { url, names in
            // Burrow only knows the files from the IPA.
            try yours.contains(url.path) ? TweakFixer.mentions(url, names) : mentions(url, names)
        }
        tweaks.log.forEach(log)
        notes += tweaks.notes
        var entitlements: [String: Data] = [:]
        var expected: [String: [String: Any]] = [:]
        for bundle in plan.bundles {
            do { entitlements[bundle.relativePath] = try Entitlements.xml(bundle.entitlements) } catch {
                let name = bundle.relativePath == "/" ? "the app" : bundle.relativePath
                throw fail("Signing failed", "FastSign couldn't build the entitlements for \(name).", "Try Again", "\(error)")
            }
            expected[bundle.relativePath] = bundle.entitlements
        }
        steps.mark("tweaks")
        return Prepared(plan: plan, notes: notes, inside: facts.inside, entitlements: entitlements, expected: expected, removed: hygiene.removed, steps: steps)
    }

    static func describe(_ prepared: Prepared, info: [String: Any], signed: Signed, sizeBytes: Int64, signSeconds: Double) -> Output {
        let rawVersion = (info["CFBundleShortVersionString"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = rawVersion.isEmpty ? "1.0" : rawVersion
        return Output(
            signed: signed,
            bundleID: info["CFBundleIdentifier"] as? String ?? prepared.plan.finalBundleID,
            version: version,
            build: info["CFBundleVersion"] as? String ?? "1",
            name: InstallTitle.fromInfo(info),
            sizeBytes: sizeBytes,
            signSeconds: signSeconds,
            notes: prepared.notes,
            inside: prepared.inside,
            groupLedger: prepared.plan.groupLedger,
            riskyEntitlements: EntitlementPlanner.riskyKept(prepared.plan)
        )
    }

    static func freeSpace(_ url: URL) -> Int64? {
        #if os(Linux)
        return nil
        #else
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #endif
    }

    private final class Counter: @unchecked Sendable {
        private var count = 0
        private let lock = NSLock()
        func increment() -> Int { lock.withLock { count += 1; return count } }
    }

    /// Folders zsign signs on their own: every .app, .appex and .xpc, and the others if they really have code in them.
    /// If not, they're just files. The app comes first.
    private struct CodeBundle {
        var dir: URL
        var rel: String              // "/" = the app, else relative to it
        var exe: String?
    }

    private static func codeBundles(_ app: URL) -> [CodeBundle] {
        func executable(_ dir: URL) -> String? {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty else { return nil }
            return exe
        }
        let fm = FileManager.default
        let root = app.standardizedFileURL
        var bundles = [CodeBundle(dir: root, rel: "/", exe: executable(root))]
        for (rel, kind) in FileTree.list(root.path) where kind == .dir {
            let ext = (rel as NSString).pathExtension
            guard ["app", "appex", "xpc", "framework", "xctest", "bundle"].contains(ext) else { continue }
            let dir = root.appendingPathComponent(rel, isDirectory: true)
            var exe = executable(dir)
            if ext == "bundle", let name = exe {
                let file = dir.appendingPathComponent(name)
                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: file.path, isDirectory: &isDir)
                if !exists || isDir.boolValue || !ZS.isMachO(file) { exe = nil }
            }
            guard exe != nil || ["app", "appex", "xpc"].contains(ext) else { continue }
            bundles.append(CodeBundle(dir: dir, rel: rel, exe: exe))
        }
        return bundles
    }

    /// Checks everything we signed: every signature, every permission, and every file against the seal. Returns how
    /// many files are in the app's seal.
    @discardableResult
    static func verify(app: URL, expected: [String: [String: Any]], profile: ProvisioningProfile, log: Log) throws -> Int {
        let bundles = codeBundles(app)
        let fm = FileManager.default
        var exes: [String: (dir: URL, rel: String)] = [:]
        for bundle in bundles {
            guard let exe = bundle.exe else { continue }
            var paths = [exe]
            let dirPath = bundle.dir.standardizedFileURL.path
            // Walk the bundle only when the executable is a link: a plain file needs no resolving.
            if (try? fm.destinationOfSymbolicLink(atPath: dirPath + "/" + exe)) != nil {
                let kinds = Dictionary(FileTree.list(dirPath).map { ($0.rel, $0.kind) }, uniquingKeysWith: { a, _ in a })
                if let target = resolveExecutable(exe, dirPath: dirPath, kinds: kinds) { paths.append(target) }
            }
            for path in paths {
                exes[bundle.dir.appendingPathComponent(path).standardizedFileURL.path] = (bundle.dir, bundle.rel)
            }
        }
        var checked = 0
        for item in FileTree.list(app.path) where item.kind == .file {
            let url = app.appendingPathComponent(item.rel)
            guard ZS.isMachO(url) else { continue }
            let bundle = exes[url.standardizedFileURL.path]
            let rel = item.rel
            let signedXML: String?
            do { signedXML = try ZS.verifyMachO(url, bundleDir: bundle?.dir) } catch let error as ZSignFailure {
                throw fail("Signature check failed", "\(error.reason) File: \(rel).", "Try Again", error.description)
            }
            if let bundle, let plan = expected[bundle.rel] {
                let got = Entitlements.parse(signedXML)
                if !Entitlements.equal(got, plan) {
                    throw fail("Signature check failed", "Entitlements in \(rel) aren't what FastSign planned.", "Try Again",
                               "expected: \(plan)\nsigned: \(got)")
                }
            }
            checked += 1
        }
        guard let embedded = try? Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")), embedded == profile.raw else {
            throw fail("Signature check failed", "The provisioning profile wasn't embedded in the app.", "Try Again")
        }
        var hashes: [String: Data] = [:]
        var sealed = 0, own = 0
        for bundle in bundles {
            let files = try checkSeal(bundle, bundles: bundles, hashes: &hashes)
            sealed += files
            if bundle.rel == "/" { own = files }
        }
        log("Verified \(checked) Mach-O files and \(sealed) sealed files in \(bundles.count) bundles")
        return own
    }

    /// The real executable, if it's a link. nil if the link goes outside the bundle, round in circles, or nowhere.
    /// zsign does the same.
    private static func resolveExecutable(_ exe: String, dirPath: String, kinds: [String: FileTree.Kind]) -> String? {
        let fm = FileManager.default
        guard !exe.hasPrefix("/") else { return nil }
        var pending = exe.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var done: [String] = []
        var hops = 0
        while !pending.isEmpty {
            let part = pending.removeFirst()
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if done.isEmpty { return nil }
                done.removeLast()
                continue
            }
            done.append(part)
            let rel = done.joined(separator: "/")
            guard let kind = kinds[rel] else { return nil }
            if kind == .link {
                if hops >= 40 { return nil }
                hops += 1
                guard let target = try? fm.destinationOfSymbolicLink(atPath: dirPath + "/" + rel), !target.hasPrefix("/") else { return nil }
                done.removeLast()
                pending.insert(contentsOf: target.split(separator: "/", omittingEmptySubsequences: false).map(String.init), at: 0)
                continue
            }
            if !pending.isEmpty && kind != .dir { return nil }
            if pending.isEmpty && kind != .file { return nil }
        }
        return done.isEmpty ? nil : done.joined(separator: "/")
    }

    private final class Hashing: @unchecked Sendable {
        private let lock = NSLock()
        private var next = 0
        private(set) var found: [String: Data] = [:]
        func take(of count: Int) -> Int? { lock.withLock { defer { next += 1 }; return next < count ? next : nil } }
        func add(_ some: [String: Data]) { lock.withLock { found.merge(some) { $1 } } }
    }

    /// Hashes files on 4 threads. Each takes the next one when it's done, so one huge file doesn't hold up the rest.
    /// What can't be read is left out.
    private static func hashAll(_ paths: [String]) -> [String: Data] {
        let work = Hashing()
        DispatchQueue.concurrentPerform(iterations: min(4, paths.count)) { _ in
            var mine: [String: Data] = [:]
            while let i = work.take(of: paths.count) { mine[paths[i]] = ZS.sha256(URL(fileURLWithPath: paths[i])) }
            work.add(mine)
        }
        return work.found
    }

    /// Compares a bundle's seal with what's on disk. `hashes` remembers what we've hashed, because files in nested
    /// bundles come up more than once. If a folder has a hash of its own in there, it needs its own seal.
    private static func checkSeal(_ bundle: CodeBundle, bundles: [CodeBundle], hashes: inout [String: Data]) throws -> Int {
        let fm = FileManager.default
        let name = bundle.rel == "/" ? "the app" : bundle.rel
        func shown(_ rel: String) -> String { bundle.rel == "/" ? rel : bundle.rel + "/" + rel }
        func bad(_ what: String, _ rel: String) -> InstallFailure {
            fail("Signature check failed", "\(what): \(shown(rel)).", "Try Again", "seal of \(name)")
        }
        let resourcesURL = bundle.dir.appendingPathComponent("_CodeSignature/CodeResources")
        guard let data = try? Data(contentsOf: resourcesURL),
              let resources = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let files2 = resources["files2"] as? [String: Any] else {
            throw fail("Signature check failed", "\(name) has no resource seal (CodeResources).", "Try Again")
        }
        if bundle.rel == "/", files2["embedded.mobileprovision"] == nil {
            throw fail("Signature check failed", "The embedded profile isn't sealed.", "Try Again")
        }
        let nested = files2.compactMap { key, value in (value as? [String: Any])?["cdhash"] != nil ? key : nil }
        for rel in nested
        where !bundles.contains(where: { $0.dir.standardizedFileURL.path == bundle.dir.appendingPathComponent(rel).standardizedFileURL.path }) {
            throw bad("A nested bundle sealed by cdhash has no seal of its own", rel)
        }
        // iOS never counts these at the top of a bundle, so sealed ones read as deleted.
        if let stray = files2.keys.first(where: { key in
            ["CodeResources", "_CodeSignature", "_MASReceipt"].contains { key == $0 || key.hasPrefix($0 + "/") } }) {
            throw bad("A signature file is sealed as part of the app", stray)
        }
        func underNested(_ rel: String) -> Bool { nested.contains { rel == $0 || rel.hasPrefix($0 + "/") } }
        func omitted(_ rel: String) -> Bool {
            rel == "Info.plist" || rel == "PkgInfo" || (rel as NSString).lastPathComponent == ".DS_Store" || rel.hasSuffix(".lproj/locversion.plist")
        }

        var seen = Set<String>()
        var sealed: [(rel: String, path: String, hash: Data)] = []
        let dirPath = bundle.dir.standardizedFileURL.path
        let items = FileTree.list(dirPath)
        let kinds = Dictionary(items.map { ($0.rel, $0.kind) }, uniquingKeysWith: { a, _ in a })
        let exe = bundle.exe
        let exeTarget = exe.flatMap { resolveExecutable($0, dirPath: dirPath, kinds: kinds) }
        for (rel, kind) in items {
            if kind == .dir { continue }
            if rel == "_CodeSignature/CodeResources" || omitted(rel) || underNested(rel) { continue }
            if let exe, rel == exe {
                if kind != .link { continue }
            } else if let exeTarget, rel == exeTarget {
                continue
            }
            seen.insert(rel)
            guard let entry = files2[rel] else { throw bad("A file isn't covered by the seal", rel) }
            let seal = entry as? [String: Any]
            let path = dirPath + "/" + rel
            if kind == .link {
                guard let expected = seal?["symlink"] as? String else { throw bad("A symlink is sealed as a file", rel) }
                if (try? fm.destinationOfSymbolicLink(atPath: path)) != expected {
                    throw bad("A symlink points somewhere other than its seal says", rel)
                }
                continue
            }
            guard kind == .file else { throw bad("Not a file or a symlink", rel) }
            if seal?["symlink"] != nil { throw bad("A file is sealed as a symlink", rel) }
            guard let expected = seal?["hash2"] as? Data else { throw bad("A file is sealed without a SHA-256", rel) }
            sealed.append((rel, path, expected))
        }
        hashes.merge(hashAll(sealed.map(\.path).filter { hashes[$0] == nil })) { $1 }
        for file in sealed {
            guard let actual = hashes[file.path] else { throw bad("A sealed file can't be read", file.rel) }
            if actual != file.hash { throw bad("A file doesn't match its seal", file.rel) }
        }
        for (rel, value) in files2 where !seen.contains(rel) && !underNested(rel) && !omitted(rel) {
            if (value as? [String: Any])?["optional"] as? Bool == true { continue }
            throw bad("A sealed file is missing", rel)
        }
        return seen.count
    }
}
