import Foundation

/// The signing profile, not the certificate fingerprint, supplies the installed identifier.
enum CertificateIDPolicy {
    /// Whether the app's page has the switch too. Customise has it for every app. Our own listings can say for
    /// themselves. A file you opened goes by its bundle ID. Not for other people's sources, because the ID they list
    /// isn't always the app's.
    static func suggested(app: String, feedID: String?, flag: Bool?, imported: Bool = false) -> Bool {
        let ours = feedID?.isEmpty == false
        guard ours || imported else { return false }
        return (ours ? flag : nil) ?? ["com.google.ios.youtube", "com.google.ios.youtubemusic", "com.spotify.client"].contains(app.lowercased())
    }

    static func target(_ identifier: String, team: String) -> String? {
        guard !team.isEmpty, identifier.hasPrefix(team + ".") else { return nil }
        let id = String(identifier.dropFirst(team.count + 1))
        guard id.count <= 155, id.contains("."), !id.split(separator: ".", omittingEmptySubsequences: false).contains(""),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 })
        else { return nil }
        return id
    }

    enum Status: Equatable {
        case available, uncertain, occupied, own, existing
        /// Another app had it, and nothing says that app is still here. Whoever deleted it knows.
        case left
        var blocked: Bool { self == .occupied || self == .own }
    }

    /// `seen`: Library found the copy it knows about. iOS often can't tell us, and a record alone doesn't mean it's
    /// still there.
    static func status(id: String, ownID: String?, installed: Bool?, knownOwner: Bool?,
                       sameTeam: Bool, seen: Bool = true) -> Status {
        if id.lowercased() == ownID?.lowercased() { return .own }
        if installed == false { return .available }
        if knownOwner == true && sameTeam { return installed == true || seen ? .existing : .uncertain }
        if installed == true || (knownOwner != nil && seen) { return .occupied }
        if knownOwner != nil { return .left }
        return .uncertain
    }
}
