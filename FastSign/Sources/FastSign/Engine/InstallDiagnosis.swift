import Foundation

// Pure decisions for the install path, kept free of UIKit so tools/engine-linux can test them:
//   InstallTitle      the name in Apple's prompt is never empty
//   InstallWatch      when an install has landed, been refused or run out of time
//   QueueWatch        when iOS keeps an install waiting for its turn
//   HoldWatch         when an update looks held by the app still being open
//   InstallDiagnosis  the most likely reason iOS refused an install, in plain words
//   DownloadCopy      HTTP failures without codes on screen

// MARK: - The install title

enum InstallTitle {
    /// The first one that isn't empty. Apple's prompt fails without a title, so if there's nothing else we use the end
    /// of the bundle ID, or "App".
    static func pick(_ candidates: [String?], bundleID: String = "") -> String {
        for candidate in candidates {
            let trimmed = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let tail = bundleID.split(separator: ".").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return tail.isEmpty ? "App" : tail
    }

    /// CFBundleDisplayName, then CFBundleName, then CFBundleExecutable, skipping empty strings.
    static func fromInfo(_ info: [String: Any], preferred: String? = nil) -> String {
        pick([preferred, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String,
              info["CFBundleExecutable"] as? String], bundleID: info["CFBundleIdentifier"] as? String ?? "")
    }
}

// MARK: - Watching iOS install the app

/// iOS has the whole app. Did it land, did iOS say no, or is it still going? Nobody tells us, so we have to work it
/// out.
///
/// If the app answers our scheme, it's there. LSApplicationProxy is good too, but it's broken on some iOS 27 builds.
/// iOS never tells us about "Unable to Install". So we look for things that don't happen when it works: the progress
/// was there and then it's gone, or iOS showed an alert and now nothing's moving.
struct InstallWatch {
    enum Verdict: Equatable {
        case waiting
        case installed(String)
        /// Nothing can confirm an install on this iOS: the transfer finished, assume it worked.
        case assumed
        case refused(String)
        case timedOut
    }

    struct Tick {
        var elapsed: TimeInterval            // since iOS had the whole app
        var schemeAnswers = false
        var proxyShowsNewBuild = false       // LSApplicationProxy: installed, not a placeholder, our build
        var progress: Double?                // iOS's install progress for the bundle ID, nil when none
        var sinceActiveAgain: TimeInterval?  // seconds since FastSign came back after going inactive mid-install
    }

    var hasScheme: Bool
    var proxyReliable: Bool
    var limit: TimeInterval
    var workingLimit: TimeInterval
    /// How long to wait after the progress disappears. An app that worked answers within a second or two, but give it a
    /// bit more.
    var vanishGrace: TimeInterval = 12
    /// Seconds back in FastSign, after going inactive mid-install, with nothing happening.
    var alertGrace: TimeInterval = 8

    private(set) var sawProgress = false
    private var progressGoneAt: TimeInterval?

    init(hasScheme: Bool, proxyReliable: Bool, limit: TimeInterval, workingLimit: TimeInterval) {
        self.hasScheme = hasScheme
        self.proxyReliable = proxyReliable
        self.limit = limit
        self.workingLimit = max(limit, workingLimit)
    }

    /// How long iOS can take when it doesn't tell us anything: 2 minutes, plus 3 for each GB. Better to wait too long
    /// than to say it failed right before it lands.
    static func limit(bytes: Int64) -> TimeInterval { 120 + 180 * gigabytes(bytes) }

    /// Same, but iOS says it's still working: 10 minutes, plus 10 for each GB. It really can sit there for minutes. A 2
    /// GB app on an iPhone 15 took over three.
    static func workingLimit(bytes: Int64) -> TimeInterval { 600 + 600 * gigabytes(bytes) }

    private static func gigabytes(_ bytes: Int64) -> Double { Double(max(0, bytes)) / 1_000_000_000 }

    /// The old copy has to be closed first, so leave time to read that and do it.
    static func updateLimit(bytes: Int64) -> TimeInterval { 300 + limit(bytes: bytes) }

    mutating func step(_ tick: Tick) -> Verdict {
        if tick.schemeAnswers { return .installed("check scheme answers") }
        if proxyReliable && tick.proxyShowsNewBuild { return .installed("new build installed") }
        let canConfirm = hasScheme || proxyReliable
        if !canConfirm { return tick.elapsed > 5 ? .assumed : .waiting }

        if let progress = tick.progress, progress >= 0 {
            sawProgress = true
            progressGoneAt = nil
        } else if sawProgress {
            let gone = progressGoneAt ?? tick.elapsed
            progressGoneAt = gone
            if tick.elapsed - gone >= vanishGrace {
                return .refused("iOS's progress ended and the app didn't land")
            }
        }
        // They came back from iOS's alert. Only counts if this iOS shows us progress, or we'd say it failed just
        // because someone looked away.
        if sawProgress, tick.progress == nil, let back = tick.sinceActiveAgain, back >= alertGrace {
            return .refused("back in FastSign and nothing is installing")
        }
        let working = (tick.progress ?? -1) >= 0
        return tick.elapsed > (working ? workingLimit : limit) ? .timedOut : .waiting
    }
}

/// iOS only installs a few apps at once, App Store updates included. It asks how big our app is straight away, but only
/// gets it when it's its turn. If we give up too early, iOS won't try again for five minutes.
enum QueueWatch {
    /// iOS starts fetching within a second when nothing is ahead.
    static let quiet: TimeInterval = 8
    static let limit: TimeInterval = 600

    enum Verdict: Equatable { case starting, queued, gaveUp }

    /// `elapsed`: seconds since iOS asked for the size, with no fetch yet.
    static func judge(elapsed: TimeInterval) -> Verdict {
        elapsed > limit ? .gaveUp : elapsed >= quiet ? .queued : .starting
    }
}

/// From iOS 26 on, an app doesn't update while it's open, and iOS doesn't say so. We can't see if it's open either. All
/// we know is that iOS has everything and nothing's happening.
struct HoldWatch {
    /// Replacing a copy iOS would accept an update to, on an iOS that holds updates.
    var possible: Bool
    /// How long nothing has to happen. Longer for big apps, because iOS checks those for a while without saying
    /// anything.
    var quiet: TimeInterval

    private var lastProgress: Double?
    private var movedAt: TimeInterval = 0

    init(possible: Bool, bytes: Int64) {
        self.possible = possible
        quiet = 8 + 10 * Double(max(0, bytes)) / 1_000_000_000
    }

    static func possible(replacing: Bool, installedTeam: String?, signingTeam: String, iOS: String) -> Bool {
        guard replacing, InstallDiagnosis.atLeast(iOS, 26, 0) else { return false }
        guard let installedTeam, !installedTeam.isEmpty, !signingTeam.isEmpty else { return true }
        return installedTeam == signingTeam
    }

    /// `elapsed`: seconds since iOS had the whole app.
    mutating func isHeld(elapsed: TimeInterval, progress: Double?) -> Bool {
        if let progress, abs(progress - (lastProgress ?? -1)) >= 0.005 {
            lastProgress = progress
            movedAt = elapsed
        }
        return possible && elapsed - movedAt >= quiet
    }
}

// MARK: - Why iOS refused

enum InstallDiagnosis {
    /// Where the install stopped.
    enum Moment: String, Sendable {
        case refused        // iOS fetched the app, then didn't install it ("Unable to Install")
        case tooLong        // iOS fetched the app and never finished
        case notFetched     // Apple's prompt was up and iOS never asked for the app
    }

    enum Cause: String, CaseIterable, Sendable {
        case revoked, expired, deviceNotInProfile, otherTeam, otherAppID, storage, updateHeld, entitlement, maybeOtherTeam,
             certificateIDInUse, stillInstalling, unseenCopy, iOS270, iOS272, unexplained, developerMode
    }

    struct Facts: Sendable {
        var moment: Moment
        var revoked: Bool?                   // OCSP, re-asked after the failure when possible
        var expired = false
        var deviceIncluded: Bool?            // DeviceContext against the signing profile
        var signingTeam = ""
        var installedTeam: String?           // the copy on this iPhone before we started, when known
        var replacing = false                // a copy with this bundle ID was there before we started
        /// We didn't see another copy, but this iOS hides apps from us, so there might be one.
        var copyMayBeHidden = false
        var kind: Certificate.Kind = .unknown
        /// FastSign itself only runs with Developer Mode on, so it must be on.
        var developerModeOn = false
        var freeBytes: Int64?
        var appBytes: Int64 = 0              // the signed app, about what installd unpacks
        var riskyEntitlements: [String] = [] // kept because the profile grants them, but installd has refused them
        var iOS = ""                         // "27.2"
        /// This install used the profile's explicit ID through Use certificate ID.
        var usesCertificateID = false
        /// They said it's fine to replace this copy.
        var replacingCertificateApp = false
        /// The whole App IDs of the copy that was there and of this build, when known.
        var installedAppID: String?
        var signingAppID: String?
        /// The update sat still with the old copy possibly open (HoldWatch).
        var held = false
        /// iOS was still busy with it when we stopped waiting, so it hasn't said no.
        var stillInstalling = false
        var appName = ""

        /// Free space installd wants: the app plus 10% and 200 MB.
        var spaceNeeded: Double { Double(appBytes) * 1.1 + 200_000_000 }
    }

    struct Verdict: Equatable, Sendable {
        var cause: Cause
        var title: String
        var reason: String                   // one sentence
        var action: String                   // what to do, shown after the reason
        var others: [Cause]                  // the other causes that fit, most likely first (log only)
    }

    /// Everything it could be, best guess first. Things we know for sure come before things that are likely. There's
    /// always at least "unexplained".
    static func rank(_ facts: Facts) -> [Cause] {
        var causes: [Cause] = []
        if facts.moment != .notFetched {
            if facts.revoked == true { causes.append(.revoked) }
            if facts.expired { causes.append(.expired) }
            if facts.deviceIncluded == false { causes.append(.deviceNotInProfile) }
            if let installed = facts.installedTeam, !installed.isEmpty, !facts.signingTeam.isEmpty,
               installed != facts.signingTeam {
                causes.append(.otherTeam)
            } else if facts.replacing, let old = facts.installedAppID, let new = facts.signingAppID,
                      !old.isEmpty, !new.isEmpty, old != new {
                causes.append(.otherAppID)
            }
            if let free = facts.freeBytes, facts.appBytes > 0, Double(free) < facts.spaceNeeded { causes.append(.storage) }
            if facts.held { causes.append(.updateHeld) }
            if !facts.riskyEntitlements.isEmpty { causes.append(.entitlement) }
            if facts.replacing && (facts.installedTeam ?? "").isEmpty && !facts.replacingCertificateApp {
                causes.append(.maybeOtherTeam)
            }
            // Only if we actually saw a copy with this ID.
            if certificateIDConflict(facts), !causes.contains(.otherTeam), !causes.contains(.maybeOtherTeam) {
                causes.append(.certificateIDInUse)
            }
            if facts.moment == .tooLong, facts.stillInstalling { causes.append(.stillInstalling) }
            // No App Store app has the certificate's ID, so this doesn't tell us anything.
            if facts.copyMayBeHidden, !facts.replacing, !facts.usesCertificateID { causes.append(.unseenCopy) }
        } else {
            if version(facts.iOS, is: 27, 0) { causes.append(.iOS270) }
            if atLeast(facts.iOS, 27, 2) { causes.append(.iOS272) }
        }
        causes.append(.unexplained)
        // Comes last, so it only ends up in the log. We can't tell that Developer Mode is off, only that we don't know
        // if it's on.
        if facts.moment != .notFetched, facts.kind == .development || facts.kind == .adHoc, !facts.developerModeOn {
            causes.append(.developerMode)
        }
        return causes
    }

    static func verdict(_ facts: Facts) -> Verdict {
        let ranked = rank(facts)
        let top = ranked[0]
        let (title, reason, action) = copy(top, facts)
        return Verdict(cause: top, title: title, reason: reason, action: action, others: Array(ranked.dropFirst()))
    }

    /// Title, one-sentence reason and what to do. No error codes, no jargon.
    static func copy(_ cause: Cause, _ facts: Facts) -> (String, String, String) {
        switch cause {
        case .revoked:
            return ("Certificate revoked", "Apple has revoked this certificate, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .expired:
            return ("Certificate expired", "This certificate has expired, so iOS refused the app.",
                    "Add a new certificate in Library")
        case .deviceNotInProfile:
            return ("This certificate isn't for this iPhone", "It was made for other devices, so iOS refused the app.",
                    "Use a certificate made for this iPhone")
        case .otherTeam:
            return ("Another copy is in the way", "A copy of this app from another developer is installed, and iOS won't replace it.",
                    certificateIDConflict(facts)
                        ? "Turn off Use certificate ID to install alongside it, or delete the old copy first; that clears its data"
                        : "Delete the old copy first; that clears its data")
        case .otherAppID:
            return ("This certificate can't update the app", "The copy on this iPhone was signed under a different App ID, and iOS won't replace it.",
                    "Use the certificate and profile it was installed with, or delete the old copy first; that clears its data")
        case .updateHeld:
            return ("The update didn't finish", "iOS has the update but didn't finish it, which usually means the app is still open.",
                    "Close \(name(facts)) in the app switcher, then Try Again")
        case .storage:
            return ("Not enough space", "iOS ran out of space while installing the app.",
                    "Free up \(SpacePlan.format(max(0, Int64(facts.spaceNeeded) - (facts.freeBytes ?? 0)))) and Try Again")
        case .entitlement:
            let what = facts.riskyEntitlements.first.map(friendlyEntitlement) ?? "a capability"
            return ("iOS refused the app", "The app asks for \(what), which iOS can refuse even when the profile allows it.",
                    "Try another build of the app, or a different certificate")
        case .developerMode:
            return ("Developer Mode may be off", "Apps signed with this kind of certificate only install with Developer Mode on.",
                    "Turn it on in Settings, Privacy & Security, then Try Again")
        case .maybeOtherTeam:
            return ("iOS didn't install the app", "A copy of this app is already installed, and iOS won't replace one from another developer.",
                    certificateIDConflict(facts)
                        ? "Turn off Use certificate ID to install alongside it"
                        : "If it didn't come from this certificate, delete the old copy first; that clears its data")
        case .certificateIDInUse:
            return ("Certificate ID in use", "A copy is already installed with this ID, and iOS didn't replace it.",
                    "Turn off Use certificate ID to install alongside it")
        case .stillInstalling:
            return ("iOS hasn't finished installing the app", "It's taking much longer than usual.",
                    "Check your Home Screen before trying again")
        case .unseenCopy:
            return ("iOS didn't install the app", "iOS refused it without saying why.",
                    "If you already have \(facts.appName.isEmpty ? "this app" : facts.appName), use the certificate it was installed with. Deleting it also works, but clears its data")
        case .iOS270:
            return ("iOS didn't fetch the app", "iOS 27.0 sometimes blocks the hand-off from Apple's prompt.",
                    "Restart this iPhone and Try Again, or update iOS")
        case .iOS272:
            return ("iOS didn't fetch the app", "iOS 27.2 sometimes asks to try again without fetching anything.",
                    "Try Again; if it happens twice, restart this iPhone")
        case .unexplained where facts.replacing:
            return ("iOS didn't update the app", "iOS refused the update without saying why.",
                    "Close \(name(facts)) in the app switcher, then Try Again")
        case .unexplained:
            return ("iOS didn't install the app", "iOS refused it without saying why.",
                    "Ask the certificate's owner to accept Apple's latest agreement at developer.apple.com, then Try Again")
        }
    }

    private static func name(_ facts: Facts) -> String { facts.appName.isEmpty ? "the app" : facts.appName }

    /// One line per cause for the copyable log.
    static func logLines(_ verdict: Verdict) -> [String] {
        let others = verdict.others.filter { $0 != .unexplained }
        return ["Most likely: \(verdict.cause.rawValue)"]
            + (others.isEmpty ? [] : ["Also possible: " + others.map(\.rawValue).joined(separator: ", ")])
    }

    /// Only a problem if we saw a copy with this ID and it isn't the one they agreed to replace. Unless it's from
    /// another team.
    private static func certificateIDConflict(_ facts: Facts) -> Bool {
        guard facts.usesCertificateID else { return false }
        let installed = facts.installedTeam ?? ""
        let otherTeam = !installed.isEmpty && !facts.signingTeam.isEmpty && installed != facts.signingTeam
        if facts.replacingCertificateApp && !otherTeam { return false }
        return facts.replacing || !installed.isEmpty
    }

    static func friendlyEntitlement(_ key: String) -> String {
        switch key {
        case "com.apple.developer.media-device-discovery-extension": return "media device discovery"
        default:
            let last = key.split(separator: ".").last.map(String.init) ?? key
            return last.replacingOccurrences(of: "-", with: " ")
        }
    }

    /// Major and minor of a dotted version ("27" is 27.0), nil when there's no number.
    private static func majorMinor(_ version: String) -> (Int, Int)? {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return nil }
        return (major, parts.count > 1 ? parts[1] : 0)
    }

    static func version(_ version: String, is major: Int, _ minor: Int) -> Bool {
        majorMinor(version).map { $0 == (major, minor) } ?? false
    }

    static func atLeast(_ version: String, _ major: Int, _ minor: Int) -> Bool {
        majorMinor(version).map { $0 >= (major, minor) } ?? false
    }
}

// MARK: - Download failures, no codes on screen

enum DownloadCopy {
    /// Reason and action for an HTTP status. The code itself goes to the log only.
    static func http(_ code: Int) -> (reason: String, action: String) {
        switch code {
        case 404, 410: return ("The source no longer has this build.", "Try another build or source")
        case 401, 403: return ("The source refused the download.", "Try another build or source")
        case 429: return ("The source is limiting downloads right now.", "Try Again in a few minutes")
        case 500...599: return ("The source's server had a problem.", "Try Again later")
        default: return ("The source didn't send the app.", "Try Again")
        }
    }
}
