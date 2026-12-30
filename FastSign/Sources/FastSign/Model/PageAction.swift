import Foundation

/// What the big button does. No progress in here, or every row would redraw all the time.
enum PageAction: Equatable, Sendable {
    case get, update, open, reinstall, progress, blocked

    /// The button label. Progress and the blocked state draw their own copy.
    var title: String? {
        switch self {
        case .get: "Get"
        case .update: "Update"
        case .open: "Open"
        case .reinstall: "Reinstall"
        case .progress, .blocked: nil
        }
    }

    var symbol: String? {
        switch self {
        case .get: "icloud.and.arrow.down"
        case .update, .reinstall: "arrow.clockwise"
        case .open, .progress, .blocked: nil
        }
    }

    /// Works out what the button says.
    ///
    /// `versionOrder` is positive if this build is newer. `needsReapply`: you've changed something since.
    /// `isSomethingElse`: it's not a version of what you have. `isFile`: you opened it from a file, so you want to
    /// install it. That one never says Open.
    ///
    /// Something else is always Get. Newer is Update, older is Open. The same version is Reinstall, but only if we're
    /// sure it's another build. If we're not sure, it's Open.
    static func resolve(versionOrder: Int, selected: PageBuildIdentity, installed: PageBuildIdentity,
                        needsReapply: Bool, isSomethingElse: Bool = false, isFile: Bool = false) -> PageAction {
        if isSomethingElse { return .get }
        if versionOrder > 0 { return .update }
        if isFile { return .reinstall }
        if versionOrder == 0, PageBuildIdentity.match(selected, installed) == .different { return .reinstall }
        return needsReapply ? .reinstall : .open
    }
}

/// What we can compare: the store's ID, where the file is, or the name. If one of them's missing we don't know, and
/// then we don't offer Reinstall.
struct PageBuildIdentity: Equatable, Sendable {
    var variant: String?
    /// nil means the plain app here, not that nobody saved it.
    var variantKnown: Bool
    var location: String?
    var feedID: String?

    init(variant: String?, variantKnown: Bool = true, downloadURL: URL?, feedID: String? = nil) {
        self.variant = variant
        self.variantKnown = variantKnown
        self.location = downloadURL.map(Self.location(of:))
        self.feedID = feedID.flatMap { $0.isEmpty ? nil : $0 }
    }

    enum Match: Equatable, Sendable { case same, different, uncertain }

    static func match(_ a: PageBuildIdentity, _ b: PageBuildIdentity) -> Match {
        if let fa = a.feedID, let fb = b.feedID {
            if fa == fb { return .same }
        }
        if let la = a.location, let lb = b.location {
            if la == lb { return .same }
            return .different
        }
        if let fa = a.feedID, let fb = b.feedID, fa != fb { return .different }
        if a.variantKnown, b.variantKnown {
            return normalisedVariant(a.variant) == normalisedVariant(b.variant) ? .same : .different
        }
        return .uncertain
    }

    /// Enough of a link to tell if it's the same file. Our own links have a token in them that changes every day, so
    /// leave that out.
    static func location(of url: URL) -> String {
        if url.isFileURL { return "file:" + url.standardizedFileURL.path }
        let host = (url.host() ?? "").lowercased()
        var parts = url.pathComponents.filter { $0 != "/" }
        if host == "fastsign.dev" || host.hasSuffix(".fastsign.dev") {
            if parts.count >= 4, parts[0] == "d", parts[2] == "uploads" { parts.remove(at: 1) }
        }
        return host + "/" + parts.joined(separator: "/")
    }

    static func normalisedVariant(_ text: String?) -> String? {
        guard let text else { return nil }
        let folded = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        return folded.isEmpty ? nil : folded
    }
}
