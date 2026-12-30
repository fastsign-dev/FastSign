import Foundation
import UIKit

/// Remembers what we installed: the scheme we gave it, the team and the App ID. Some iOS 27 builds say nothing's
/// installed, but the app still answers its scheme, so we can tell anyway. Only written when an install really worked.
enum InstallLedger {
    struct Entry: Codable, Equatable, Sendable {
        var scheme: String
        var teamID: String
        var appID: String          // the profile's application-identifier, "TEAM.*" or "TEAM.app.x"
        var at: Date
        /// Entries written before these were kept don't have them.
        var version: String?
        var build: String?
        var certificateID: String?
        var profileID: String?
    }

    private static let key = "engine.installLedger"

    static func all() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return map
    }

    private static func save(_ map: [String: Entry]) {
        if let data = try? JSONEncoder().encode(map) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func entry(_ bundleID: String) -> Entry? { all()[bundleID.lowercased()] }

    /// It worked. If another app had this scheme, that one's gone, because otherwise it wouldn't have been free.
    static func record(bundleID: String, scheme: String, teamID: String, appID: String, version: String? = nil, build: String? = nil,
                       certificateID: String? = nil, profileID: String? = nil) {
        var map = all().filter { $0.value.scheme != scheme }
        map[bundleID.lowercased()] = Entry(scheme: scheme, teamID: teamID, appID: appID, at: Date(), version: version, build: build,
                                           certificateID: certificateID, profileID: profileID)
        if map.count > 64 {
            for oldest in map.sorted(by: { $0.value.at < $1.value.at }).prefix(map.count - 64).map(\.key) {
                map[oldest] = nil
            }
        }
        save(map)
    }

    /// true if it still answers, false if it's been deleted or replaced, nil if we never installed it.
    @MainActor static func answers(_ bundleID: String) -> Bool? {
        guard let recorded = entry(bundleID), let url = URL(string: "\(recorded.scheme)://") else { return nil }
        return UIApplication.shared.canOpenURL(url)
    }
}

extension InstallLedger {
    /// Our copy is still there, and `cert` would give it another App ID. Pass `known` if you're asking about lots of
    /// apps.
    @MainActor static func changesAppID(_ bundleID: String, to cert: Certificate, known: [String: Entry]? = nil) -> Bool {
        guard let entry = (known ?? all())[bundleID.lowercased()],
              InstallAttempt.changesAppID(profile: entry.appID, team: entry.teamID, to: cert, bundleID: bundleID,
                                          whole: isWhole(bundleID)) else { return false }
        return answers(bundleID) == true
    }
}

/// Apps FastSign signed with their whole App ID, "TEAM.com.a.b", which is what we used to do. iOS only updates them with
/// the same one, so they keep it. Everything else gets the profile's.
extension InstallLedger {
    private static let wholeKey = "engine.wholeAppIDs"
    private static var savedWhole: [String] { UserDefaults.standard.stringArray(forKey: wholeKey) ?? [] }

    /// Once, on the first launch that knows about this: everything installed so far has its whole App ID. `library` has
    /// more than we do, because only 20 apps can have a scheme.
    static func rememberWhole(library: [String]) {
        guard UserDefaults.standard.object(forKey: wholeKey) == nil else { return }
        UserDefaults.standard.set(Set(library.map { $0.lowercased() }).union(all().keys).sorted(), forKey: wholeKey)
    }

    static func isWhole(_ bundleID: String) -> Bool { savedWhole.contains(bundleID.lowercased()) }

    /// Bundle IDs to sign that way now, in lower case. Not the ones we know are gone, or were installed again by another
    /// signer.
    @MainActor static func whole() -> Set<String> { Set(savedWhole.filter { answers($0) != false }) }

    /// It's installed, and this is how it was signed.
    static func signed(_ bundleID: String, whole: Bool) {
        var ids = Set(savedWhole)
        if whole { ids.insert(bundleID.lowercased()) } else { ids.remove(bundleID.lowercased()) }
        UserDefaults.standard.set(ids.sorted(), forKey: wholeKey)
    }
}

extension Workspace {
    /// If it can't even see FastSign, it's broken. Some iOS 27 builds are like that.
    static let proxyReliable: Bool = {
        guard let own = Bundle.main.bundleIdentifier, let fastSign = installed(own) else { return false }
        return !fastSign.isPlaceholder
    }()

    /// Is this app on the phone, and whose is it? Asks our own list first, that works on every iOS. nil means we can't
    /// tell.
    @MainActor static func copy(_ bundleID: String) -> (installed: Bool?, teamID: String?, version: String?) {
        let ledger = InstallLedger.entry(bundleID)
        if InstallLedger.answers(bundleID) == true {
            let proxy = proxyReliable ? installed(bundleID) : nil
            return (true, proxy?.teamID ?? ledger?.teamID, proxy?.shortVersion)
        }
        if proxyReliable {
            guard let p = installed(bundleID), !p.isPlaceholder else { return (false, nil, nil) }
            return (true, p.teamID, p.shortVersion)
        }
        // Our build is gone; something else may be there, but this iOS won't say.
        if ledger != nil { return (nil, nil, nil) }
        if let p = installed(bundleID), !p.isPlaceholder { return (true, p.teamID, p.shortVersion) }
        return (nil, nil, nil)
    }
}
