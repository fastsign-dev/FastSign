import Foundation

/// How FastSign updates itself, see docs/SELF-UPDATE.md. We sign the new version with your certificate and install it
/// over this one. Everything has to match, or you'd lose your data.
///
/// This half only decides things, so it can be tested. SelfUpdateLive.swift and InstallRun do the work.
enum SelfUpdate {
    /// The bundle ID FastSign is built with (FastSign/xtool.yml). Signers usually change it.
    static let builtBundleID = "dev.fastsign.app"
    /// fastsign:// links have to keep working after an update.
    static let ownSchemes = ["fastsign"]
    /// The schemes our apps have. The new version needs all of them too, or Library can't find anything any more.
    static let checkSchemes = (0..<20).map { String(format: "fsck%02d", $0) }
    /// CFBundleURLName of the check-scheme entry InfoPlistEditor adds to apps it installs.
    static let checkURLName = "dev.fastsign.check"

    /// Info.plist key that only beta builds have.
    static let channelKey = "FSReleaseChannel"
    static let betaChannel = "beta"

    // MARK: - Versions

    struct Version: Codable, Hashable, Sendable, CustomStringConvertible {
        var short: String     // CFBundleShortVersionString
        var build: String     // CFBundleVersion
        /// A beta. Optional, because older records don't have it.
        var beta: Bool?
        var isBeta: Bool { beta == true }
        init(short: String, build: String, beta: Bool = false) {
            self.short = short; self.build = build; self.beta = beta ? true : nil
        }
        init?(info: [String: Any]) {
            guard let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String else { return nil }
            short = version
            build = info["CFBundleVersion"] as? String ?? version
            beta = info[SelfUpdate.channelKey] as? String == SelfUpdate.betaChannel ? true : nil
        }
        var description: String {
            let name = isBeta ? "\(short) Beta" : short
            return short == build ? name : "\(name) (\(build))"
        }
        /// For a title: betas share a marketing version, so theirs keeps the build number.
        var title: String { isBeta ? description : short }
    }

    enum Order: Equatable, Sendable { case older, same, newer }

    /// Compares the version first, then the build.
    static func order(_ candidate: Version, against running: Version) -> Order {
        var result = AppInspector.compareVersions(candidate.short, running.short)
        if result == 0 { result = AppInspector.compareVersions(candidate.build, running.build) }
        return result < 0 ? .older : result > 0 ? .newer : .same
    }

    // MARK: - Who FastSign is now

    /// The FastSign that's running now, which the new one has to match.
    struct Target: Sendable, Equatable {
        var bundleID: String                  // Bundle.main.bundleIdentifier
        var running: Version
        var teamID: String?                   // signed team-identifier, else the embedded profile's
        var applicationIdentifier: String?    // signed application-identifier (installd compares it on update)
        var keychainGroups: [String] = []     // signed keychain-access-groups, first = default group
        var appGroups: [String] = []          // signed com.apple.security.application-groups
        /// DEBUG (-FSSelfUpdateAllowSame): reinstall the same version, for testing the hand-off.
        var allowSameVersion = false
        /// Return to Stable: the one older version that may be installed. nil everywhere else.
        var returningTo: Version?
        /// They opened this FastSign themselves, so any version is fine.
        var anyVersion = false
    }

    /// Whether an opened file is FastSign, going by its bundle ID. Signers change ours, so it can have the ID this copy
    /// has or the one it's built with. `taken`: Library has another app under that ID, which is a copy they installed.
    static func isOwn(_ id: String, runningID: String, taken: Bool) -> Bool {
        let id = id.lowercased()
        return id == runningID.lowercased() || (id == builtBundleID && !taken)
    }

    /// Is this FastSign? It always has the same executable name, and either our URL scheme or the check schemes.
    static func isFastSign(_ info: [String: Any]) -> Bool {
        guard info["CFBundleExecutable"] as? String == "FastSign" else { return false }
        let queries = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        return urlSchemes(info).contains("fastsign") || queries.contains("fsck00")
    }

    static func urlSchemes(_ info: [String: Any]) -> [String] {
        (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    }

    /// The options for signing ourselves: nothing customised. Only the hash is kept.
    static func signOptions(_ base: SignOptions, target: Target) -> SignOptions {
        var options = SignOptions()
        options.bundleID = target.bundleID
        options.keepURLSchemes = true
        options.expectedSHA256 = base.expectedSHA256
        return options
    }

    /// Why we won't do this: it isn't FastSign, or it isn't newer (unless you're going back to Stable or picked the file
    /// yourself). nil is fine.
    static func refusal(info: [String: Any], target: Target) -> (title: String, reason: String)? {
        guard isFastSign(info) else {
            return ("That isn't FastSign", "The update file is another app, so it wasn't signed.")
        }
        guard let version = Version(info: info) else {
            return ("Couldn't read the update", "The update file has no version number.")
        }
        if target.anyVersion { return nil }
        switch order(version, against: target.running) {
        case .newer: return nil
        case .same where target.allowSameVersion: return nil
        case .same: return ("Already up to date", "This is the FastSign you have (\(version)).")
        case .older where target.returningTo.map { order(version, against: $0) == .same && !version.isBeta } ?? false: return nil
        case .older: return ("That's an older FastSign", "The update is \(version) and this iPhone has \(target.running). FastSign doesn't go back a version.")
        }
    }

    // MARK: - Will iOS accept it as an update?

    enum Problem: Equatable, Sendable {
        /// The certificate is from another team: iOS refuses to update across teams.
        case otherTeam(running: String, signing: String)
        /// The App ID would change, and iOS won't have that.
        case appID(running: String, new: String)

        var title: String { "Can't update FastSign with this certificate" }
        var reason: String {
            switch self {
            case let .otherTeam(running, signing):
                return "FastSign was installed with a certificate from team \(running), and this one is from \(signing). iOS only updates it with the same team, so add that certificate first. Don't delete FastSign, or your certificates and Library go with it."
            case let .appID(running, new):
                return "FastSign was installed as \(running), and this certificate would make it \(new). iOS won't update it then, so add the certificate you installed it with."
            }
        }
    }

    /// The App ID for the update. Keep the one we have if the profile allows it, because iOS compares them letter by
    /// letter. Some signers leave it as "TEAM.com.*", and then we need exactly that.
    static func appID(target: Target, profileTeam: String, profileAppID: String) -> String {
        if let running = target.applicationIdentifier, !running.isEmpty,
           Entitlements.matches(pattern: profileAppID, value: running) { return running }
        return InstallAttempt.wholeAppID(profile: profileAppID, team: profileTeam, bundleID: target.bundleID)
    }

    /// What iOS would complain about. Empty means it should be fine.
    static func problems(target: Target, profileTeam: String, profileAppID: String) -> [Problem] {
        var problems: [Problem] = []
        if let team = target.teamID, !team.isEmpty, !profileTeam.isEmpty, team != profileTeam {
            problems.append(.otherTeam(running: team, signing: profileTeam))
        }
        let new = appID(target: target, profileTeam: profileTeam, profileAppID: profileAppID)
        if problems.isEmpty, let running = target.applicationIdentifier, !running.isEmpty, running != new {
            problems.append(.appID(running: running, new: new))
        }
        return problems
    }

    // MARK: - Which certificate

    struct Candidate: Sendable, Equatable {
        var id: String                 // Certificate.id: starts with the SHA-256 of the leaf
        var profileUUID: String?
        var usable: Bool               // not expired, not known revoked
        var fits = true                // iOS would accept it over the running FastSign (team and App ID)
    }

    enum PickReason: Equatable, Sendable { case installedWith, active }

    /// The certificate FastSign was signed with if you have it, otherwise the active one. `signerIDs` come from
    /// FastSign's own profile.
    static func pickCertificate(_ certs: [Candidate], signerIDs: [String], ownProfileUUID: String?,
                                activeID: String?) -> (id: String, reason: PickReason)? {
        let signers = Set(signerIDs.map { $0.lowercased() })
        let mine = certs.filter { $0.usable && signers.contains(Certificate.leafID($0.id).lowercased()) }
        if let own = ownProfileUUID, let cert = mine.first(where: { $0.profileUUID == own }) { return (cert.id, .installedWith) }
        if let cert = mine.first(where: \.fits) ?? mine.first { return (cert.id, .installedWith) }
        if let activeID, certs.contains(where: { $0.id == activeID }) { return (activeID, .active) }
        return certs.first.map { ($0.id, .active) }
    }

    // MARK: - Info.plist

    /// Changes the new version's Info.plist so it fits over this one: our bundle ID, our background tasks, our links.
    /// Schemes from an earlier signing go, or FastSign would answer its own check. Returns a line for the log for each
    /// change.
    static func rewriteInfo(_ info: inout [String: Any], target: Target, originalID: String, rel: String = "Info.plist") -> [String] {
        var log: [String] = []
        let id = target.bundleID
        if !id.isEmpty, info["CFBundleIdentifier"] as? String != id {
            log.append("\(rel): CFBundleIdentifier \(info["CFBundleIdentifier"] as? String ?? "none") -> \(id)")
            info["CFBundleIdentifier"] = id
        }
        if let ids = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] {
            let fixed = ids.map { retarget($0, to: id, from: [originalID, builtBundleID]) }
            if fixed != ids {
                log.append("\(rel): BGTaskSchedulerPermittedIdentifiers \(ids.joined(separator: ",")) -> \(fixed.joined(separator: ","))")
                info["BGTaskSchedulerPermittedIdentifiers"] = fixed
            }
        }
        var types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let before = types.count
        types.removeAll { entry in
            let schemes = entry["CFBundleURLSchemes"] as? [String] ?? []
            return entry["CFBundleURLName"] as? String == checkURLName || (!schemes.isEmpty && schemes.allSatisfy(checkSchemes.contains))
        }
        let removed = before - types.count
        if removed > 0 { log.append("\(rel): removed \(removed) check scheme entr\(removed == 1 ? "y" : "ies")") }
        let have = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
        let missing = ownSchemes.filter { !have.contains($0) }
        if !missing.isEmpty {
            types.append(["CFBundleURLName": "dev.fastsign", "CFBundleURLSchemes": missing])
            log.append("\(rel): added URL scheme \(missing.joined(separator: ", "))")
        }
        if types.count != before || !missing.isEmpty { info["CFBundleURLTypes"] = types }
        var queries = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        let absent = checkSchemes.filter { !queries.contains($0) }
        if !absent.isEmpty {
            queries += absent
            info["LSApplicationQueriesSchemes"] = queries
            log.append("\(rel): added \(absent.count) check schemes to LSApplicationQueriesSchemes")
        }
        return log
    }

    /// The same background task, but under `bundleID`.
    static func retarget(_ task: String, to bundleID: String, from prefixes: [String]) -> String {
        guard !bundleID.isEmpty, !task.hasPrefix(bundleID + ".") else { return task }
        for prefix in prefixes where !prefix.isEmpty && task.hasPrefix(prefix + ".") { return bundleID + task.dropFirst(prefix.count) }
        if let tail = task.range(of: ".install.") { return bundleID + task[tail.lowerBound...] }
        return task
    }

    // MARK: - Entitlements

    /// Keeps the keychain and App Groups this FastSign has, as far as the profile allows it. The first keychain group
    /// matters, that's where new things go. Anything we lose is in the log.
    static func pinEntitlements(_ plan: inout SigningPlan, target: Target, profile: ProvisioningProfile) {
        guard let main = plan.bundles.firstIndex(where: { $0.relativePath == "/" }) else { return }
        var entitlements = plan.bundles[main].entitlements
        let appID = appID(target: target, profileTeam: profile.teamID, profileAppID: profile.applicationIdentifier)
        if entitlements["application-identifier"] as? String != appID {
            entitlements["application-identifier"] = appID
            plan.log.append("Self-update: application-identifier \(appID), as installed")
        }
        let allowedKeychain = profile.entitlements["keychain-access-groups"] as? [String] ?? ["\(profile.teamID).*"]
        // Exactly the same groups in the same order. The certificate passwords are in the first one, so if that changes
        // they're gone.
        let keepKeychain = target.keychainGroups
        if !keepKeychain.isEmpty {
            let kept = keepKeychain.filter { group in allowedKeychain.contains { Entitlements.matches(pattern: $0, value: group) } }
            for group in keepKeychain where !kept.contains(group) {
                plan.log.append("Self-update: can't keep keychain group \(group); the certificate doesn't allow it.")
            }
            let planned = entitlements["keychain-access-groups"] as? [String] ?? []
            let merged = kept + planned.filter { group in !kept.contains { Entitlements.matches(pattern: $0, value: group) } }
            if !merged.isEmpty, merged != planned {
                entitlements["keychain-access-groups"] = merged
                plan.log.append("Self-update: keychain groups \(merged.joined(separator: ", "))")
            }
        }
        if !target.appGroups.isEmpty {
            let granted = profile.appGroups
            let kept = target.appGroups.filter { granted.contains("*") || granted.contains($0) }
            for group in target.appGroups where !kept.contains(group) {
                plan.log.append("Self-update: can't keep App Group \(group); the certificate doesn't grant it.")
            }
            let planned = entitlements["com.apple.security.application-groups"] as? [String] ?? []
            let merged = kept + planned.filter { !kept.contains($0) }
            if !merged.isEmpty, merged != planned {
                entitlements["com.apple.security.application-groups"] = merged
                plan.log.append("Self-update: App Groups \(merged.joined(separator: ", "))")
            }
        }
        plan.bundles[main].entitlements = entitlements
    }

    // MARK: - The pending record

    /// Written before the prompt opens. FastSign has to close for the update, so the next launch reads this to see how
    /// it went.
    struct Pending: Codable, Equatable, Sendable {
        enum Stage: String, Codable, Sendable {
            case prompt       // Apple's prompt is open
            case sent         // iOS has every byte of the signed app
            case handedOff    // FastSign is getting out of the way
        }
        var bundleID: String
        var from: Version
        var to: Version
        var startedAt: Date
        var stage: Stage = .prompt
        /// Which files FastSign was running from (SelfUpdateLive.copyID). An install always brings new ones.
        var copyID: String?
        /// The install log up to the hand-off, for Copy Log after the relaunch.
        var log: [String] = []
    }

    enum Outcome: Equatable, Sendable {
        case updated(Version)            // the new build is running
        case returned(Version)           // Return to Stable: the older build is running
        case notApplied(Version)         // still the old build: iOS didn't apply it
        case stale                       // too old, another app, or something else since: say nothing
    }

    static let pendingLifetime: TimeInterval = 24 * 3600

    static func outcome(_ pending: Pending, running: Version, bundleID: String, copyID: String? = nil, now: Date) -> Outcome {
        guard pending.bundleID == bundleID, now.timeIntervalSince(pending.startedAt) < pendingLifetime else { return .stale }
        if order(running, against: pending.to) == .same {
            // The same version again: the number can't tell us, but the files can.
            if pending.to == pending.from {
                if pending.stage == .prompt { return .stale }
                if let copyID, copyID == pending.copyID { return .notApplied(running) }
            }
            return pending.from.isBeta && !pending.to.isBeta && order(pending.to, against: pending.from) == .older
                ? .returned(running) : .updated(running)
        }
        if order(running, against: pending.from) == .same { return .notApplied(running) }
        return .stale
    }

    /// What the next launch says. nil for nothing.
    static func notice(_ outcome: Outcome) -> (title: String, message: String)? {
        switch outcome {
        case .updated(let version): return ("FastSign updated", "Now on \(version). Your certificates and apps are still here.")
        case .returned(let version): return ("You're back on Stable", "Now on \(version). Your certificates and apps are still here.")
        case .notApplied(let version): return ("FastSign wasn't updated", "It's still on \(version). Try again.")
        case .stale: return nil
        }
    }

    /// One small file, written in one go, so it's never half there.
    struct PendingStore: Sendable {
        var url: URL
        func load() -> Pending? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(Pending.self, from: data)
        }
        func save(_ pending: Pending) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var pending = pending
            if pending.log.count > 300 { pending.log = Array(pending.log.suffix(300)) }
            try encoder.encode(pending).write(to: url, options: .atomic)
        }
        func clear() { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Which iOS can do it

    /// Before iOS 26, iOS closes FastSign as soon as it starts updating. But FastSign is the one serving the file, so
    /// that can't work. You have to use the website there.
    static func updatesItself(iOSMajor: Int) -> Bool { iOSMajor >= 26 }

    static func browserSteps(iOSMajor: Int) -> String {
        "FastSign can't update itself on iOS \(iOSMajor). On the website, tap Install from browser and use the same certificate as before.\n\nDon't delete FastSign first. It updates in place, so your apps and certificates stay."
    }

    // MARK: - Hand-off

    /// How to get out of the way once iOS has everything. iOS 26 waits until FastSign is closed. Before that it might
    /// close us itself. `-FSSelfUpdateHandOff`, `-FSSelfUpdateSettle` and `-FSSelfUpdateExitDelay` change this for
    /// testing.
    struct HandOff: Equatable, Sendable {
        enum Action: String, Sendable, CaseIterable {
            case suspendThenExit = "suspend-exit"   // to the Home Screen, then exit
            case suspend                            // to the Home Screen only (the process lives on, keep-alive)
            case exit                               // exit where it stands
            case stay                               // do nothing (manual tests: swipe FastSign away yourself)
        }
        var action: Action = .suspendThenExit
        /// After the last byte, before acting: lets the socket drain and installd close the file.
        var settle: TimeInterval = 1.5
        /// suspendThenExit: from the Home Screen to exit.
        var exitDelay: TimeInterval = 1.0
        /// iOS started downloading but stopped for this long. It might be waiting for us to leave, so go to the Home
        /// Screen. Don't quit, we're the server.
        var stallBeforeSuspend: TimeInterval = 8

        static func standard(iOSMajor: Int) -> HandOff {
            // Only iOS 26+ gets this far (SelfUpdate.updatesItself), and it's the same on each of them.
            _ = iOSMajor
            return HandOff()
        }

        /// DEBUG overrides; unknown or missing values keep the base.
        func overridden(action: String?, settle: Double?, exitDelay: Double?) -> HandOff {
            var result = self
            if let action, let parsed = Action(rawValue: action.lowercased()) { result.action = parsed }
            if let settle, settle >= 0, settle < 120 { result.settle = settle }
            if let exitDelay, exitDelay >= 0, exitDelay < 120 { result.exitDelay = exitDelay }
            return result
        }
    }

    // MARK: - Where updates come from

    /// A newer version. `version` is nil if it's just a link to an IPA. We check that after downloading.
    struct Offer: Equatable, Sendable {
        var version: Version?
        var location: Location
        var sizeBytes: Int64?
        var sha256: String?
        /// A line or two about what's new, from the feed's "notes".
        var notes: String? = nil
    }

    /// What the feeds mean for this copy.
    enum Choice: Equatable, Sendable {
        case update(Offer)
        case upToDate(Version)
        /// Beta updates is off but a beta is running: Stable is on offer, never installed by itself.
        case returnToStable(Offer)
    }

    /// With betas on, whichever is newest, because sometimes Stable is ahead. Otherwise just Stable. A plain IPA link
    /// always goes through and gets checked later.
    static func choose(stable: Offer?, beta: Offer?, wantsBeta: Bool, running: Version, allowSame: Bool = false) -> Choice? {
        var best = stable
        if wantsBeta, let beta, let version = beta.version {
            if let current = stable {
                if let known = current.version, order(version, against: known) == .newer { best = beta }
            } else {
                best = beta
            }
        }
        guard let offer = best else { return nil }
        guard let version = offer.version else { return .update(offer) }
        switch order(version, against: running) {
        case .newer: return .update(offer)
        case .same: return allowSame ? .update(offer) : .upToDate(version)
        case .older: return running.isBeta && !wantsBeta && !version.isBeta ? .returnToStable(offer) : .upToDate(version)
        }
    }

    /// Why we're not asking about updates today. Tied to the version you have, so once you update it starts over.
    struct Snooze: Codable, Equatable, Sendable {
        var at: Date
        var running: Version
        /// You tapped Update for this version, so don't ask about it again. nil means you tapped Later, so don't ask
        /// about any.
        var only: Version?

        static let length: TimeInterval = 86_400

        func covers(_ version: Version?, running now: Version, at date: Date) -> Bool {
            guard order(now, against: running) == .same, (0..<Self.length).contains(date.timeIntervalSince(at)) else { return false }
            guard let only else { return true }
            return version.map { order($0, against: only) == .same } ?? false
        }
    }

    /// Whether to show "FastSign 1.3 is available". Not if you skipped it, and not for a day after Later.
    static func shouldPrompt(_ offer: Offer, running: Version, skipped: String?, snooze: Snooze?, now: Date) -> Bool {
        guard let version = offer.version, order(version, against: running) == .newer else { return false }
        if let skipped, skipped == version.description { return false }
        return !(snooze?.covers(version, running: running, at: now) ?? false)
    }

    enum Location: Equatable, Sendable {
        case remote(URL)      // an IPA to download
        case file(URL)        // an IPA inside FastSign's container
    }

    /// Where to look: a feed, a link to an IPA, or a file.
    enum Source: Equatable, Sendable {
        case feed(URL)
        case ipa(URL)
        case file(URL)
    }

    /// Reads the feed: {"version": "1.2", "build": "7", "url": "FastSign-1.2.ipa", "size": 123, "sha256": "…", "notes":
    /// "What's new, a line or two"}, and "channel": "beta" for betas. `url` can be relative. Only https, unless
    /// `allowHTTP` is on for testing.
    static func parseFeed(_ data: Data, feedURL: URL, allowHTTP: Bool = false) -> Offer? {
        guard let feed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let short = (feed["version"] as? String)?.trimmingCharacters(in: .whitespaces), !short.isEmpty,
              let link = feed["url"] as? String, let url = URL(string: link, relativeTo: feedURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "https" || (allowHTTP && scheme == "http") else { return nil }
        let build = (feed["build"] as? String) ?? (feed["build"] as? Int).map(String.init) ?? short
        let size = (feed["size"] as? Int).map(Int64.init) ?? (feed["size"] as? Int64)
        let sha = (feed["sha256"] as? String)?.lowercased()
        let validSHA = sha.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
        let notes = (feed["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let beta = feed["channel"] as? String == betaChannel
        return Offer(version: Version(short: short, build: build, beta: beta), location: .remote(url), sizeBytes: size, sha256: validSHA,
                     notes: notes.flatMap { $0.isEmpty ? nil : String($0.prefix(400)) })
    }

    /// What `-FSSelfUpdate` can be: a link to an IPA or a .json, a file link, or something like
    /// `Documents/FastSign.ipa`. Files have to be in our own folder.
    static func source(fromArgument raw: String, home: String) -> Source? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard url.host != nil else { return nil }
            return url.pathExtension.lowercased() == "json" ? .feed(url) : .ipa(url)
        }
        let path: String
        if let url = URL(string: value), url.isFileURL { path = url.path }
        else if value.hasPrefix("/") { path = value }
        else { path = (home as NSString).appendingPathComponent(value) }
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        return .file(file)
    }
}
