import Foundation
import UIKit

/// The iPhone half of FastSign updating itself. SelfUpdate.swift makes the decisions.
enum SelfUpdateLive {
    /// Next to the certificates, out of Documents (which Files can see).
    static let store = SelfUpdate.PendingStore(
        url: URL.applicationSupportDirectory.appending(path: "FastSign/self-update.json"))

    static var runningVersion: SelfUpdate.Version {
        SelfUpdate.Version(info: Bundle.main.infoDictionary ?? [:]) ?? .init(short: "0", build: "0")
    }

    /// Where our executable is and which file it is.
    static let copyID: String? = Bundle.main.executableURL.map { file in
        let number = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? NSNumber
        return "\(file.path) \(number?.stringValue ?? "")"
    }

    /// The running FastSign's signed entitlements, read from its own executable once.
    nonisolated(unsafe) private static let signedEntitlements: [String: Any] = {
        guard let exe = Bundle.main.executableURL else { return [:] }
        return Entitlements.parse(ZS.inspectMachO(exe).entitlements)
    }()

    /// Who the new version has to be: the same bundle ID, team, keychain and App Groups as this one.
    static func target() -> SelfUpdate.Target {
        let entitlements = signedEntitlements
        let own = ProvisioningProfile.own
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var appID = entitlements["application-identifier"] as? String
        if appID == nil, let own { appID = InstallAttempt.wholeAppID(profile: own.applicationIdentifier, team: own.teamID, bundleID: bundleID) }
        var target = SelfUpdate.Target(
            bundleID: bundleID,
            running: runningVersion,
            teamID: entitlements["com.apple.developer.team-identifier"] as? String ?? own?.teamID,
            applicationIdentifier: appID,
            keychainGroups: entitlements["keychain-access-groups"] as? [String] ?? [],
            appGroups: entitlements["com.apple.security.application-groups"] as? [String] ?? [])
        #if DEBUG
        target.allowSameVersion = UserDefaults.standard.bool(forKey: "FSSelfUpdateAllowSame")
        #endif
        return target
    }

    /// The hash of each certificate in FastSign's own profile. Same as Certificate.id.
    static var signerIDs: [String] { SelfSigner.mine?.certificateIDs ?? [] }

    @MainActor static var iOSMajor: Int { Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "") ?? 0 }

    /// false before iOS 26, where you have to update from the website. `-FSSelfUpdateByBrowser YES` pretends to be
    /// that.
    @MainActor static var updatesItself: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FSSelfUpdateByBrowser") { return false }
        #endif
        return SelfUpdate.updatesItself(iOSMajor: iOSMajor)
    }

    /// The page with Install from browser.
    static let websiteURL = URL(string: "https://app.fastsign.dev")!

    /// How to get out of the way. Can be changed with -FSSelfUpdateHandOff, -FSSelfUpdateSettle and
    /// -FSSelfUpdateExitDelay.
    @MainActor static func handOff() -> SelfUpdate.HandOff {
        let base = SelfUpdate.HandOff.standard(iOSMajor: iOSMajor)
        #if DEBUG
        let defaults = UserDefaults.standard
        func number(_ key: String) -> Double? { defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key) }
        return base.overridden(action: defaults.string(forKey: "FSSelfUpdateHandOff"), settle: number("FSSelfUpdateSettle"),
                               exitDelay: number("FSSelfUpdateExitDelay"))
        #else
        return base
        #endif
    }

    // MARK: - Where updates come from

    /// Where to look for updates. Only in official builds, or your own build would get replaced by mine. For debugging,
    /// `-FSSelfUpdate <link>`.
    static let feedInfoKey = "FSSelfUpdateFeedURL"
    /// Same, but for betas. Only used when that's turned on. For debugging, `-FSSelfUpdateBeta <feed>`.
    static let betaFeedInfoKey = "FSSelfUpdateBetaFeedURL"

    static var configuredSource: SelfUpdate.Source? {
        #if DEBUG
        if let arg = UserDefaults.standard.string(forKey: "FSSelfUpdate") {
            return SelfUpdate.source(fromArgument: arg, home: NSHomeDirectory())
        }
        #endif
        return feed(feedInfoKey)
    }

    static var betaSource: SelfUpdate.Source? {
        #if DEBUG
        let defaults = UserDefaults.standard
        if let arg = defaults.string(forKey: "FSSelfUpdateBeta") {
            return SelfUpdate.source(fromArgument: arg, home: NSHomeDirectory())
        }
        if defaults.string(forKey: "FSSelfUpdate") != nil { return nil }   // a test source stands alone
        #endif
        return feed(betaFeedInfoKey)
    }

    private static func feed(_ key: String) -> SelfUpdate.Source? {
        #if OFFICIAL_BUILD
        guard let link = Bundle.main.object(forInfoDictionaryKey: key) as? String, let url = URL(string: link),
              url.scheme?.lowercased() == "https" else { return nil }
        return .feed(url)
        #else
        return nil
        #endif
    }

    enum LookupError: Error { case unreachable, badFeed, missingFile, notAnApp }

    /// What's on offer. If it's just a link to an IPA, we don't know the version yet.
    static func offer(from source: SelfUpdate.Source) async throws -> SelfUpdate.Offer {
        var sha: String?
        #if DEBUG
        sha = UserDefaults.standard.string(forKey: "FSSelfUpdateSHA256")?.lowercased()
        #endif
        switch source {
        case .ipa(let url):
            return .init(version: nil, location: .remote(url), sizeBytes: nil, sha256: sha)
        case .file(let url):
            guard FileManager.default.fileExists(atPath: url.path) else { throw LookupError.missingFile }
            let inspection = try? await Task.detached(priority: .userInitiated) { try AppInspector.inspect(ipa: url) }.value
            guard let inspection else { throw LookupError.notAnApp }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            return .init(version: .init(short: inspection.version, build: inspection.build), location: .file(url),
                         sizeBytes: size, sha256: sha)
        case .feed(let url):
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { throw LookupError.unreachable }
            var allowHTTP = false
            #if DEBUG
            allowHTTP = true
            #endif
            guard var offer = SelfUpdate.parseFeed(data, feedURL: url, allowHTTP: allowHTTP) else { throw LookupError.badFeed }
            if offer.sha256 == nil { offer.sha256 = sha }
            return offer
        }
    }

    /// FastSign's own icon for the install screen, from Info.plist's primary icon files.
    @MainActor static var iconPNG: Data? {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let files = (icons?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String] ?? []
        for name in files.reversed() + ["AppIcon60x60", "AppIcon"] {
            if let png = UIImage(named: name)?.pngData() { return png }
        }
        return nil
    }

    // MARK: - Hand-off actions

    /// Goes to the Home Screen, as if you swiped up. FastSign keeps running.
    @MainActor static func suspendToHomeScreen() {
        UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
    }
}

/// What we'd sign the update with, and whether iOS would take it.
struct SelfUpdateReadiness {
    var certificate: Certificate?
    var reason: SelfUpdate.PickReason?
    var problems: [SelfUpdate.Problem]
    var target: SelfUpdate.Target
}

@MainActor
protocol SelfUpdating: AnyObject {
    func selfUpdateReadiness() -> SelfUpdateReadiness
    /// Like `install`, but for FastSign itself. `returningTo` is the Stable version you're going back to. Without it,
    /// anything older is a no.
    func installSelf(_ source: AppSource, sha256: String?, returningTo: SelfUpdate.Version?) -> AsyncStream<InstallStage>
}
