import Foundation

/// What the big button does. No progress in here, or every row would redraw all the time.
enum PageAction: Equatable, Sendable {
    case get, update, reinstall, progress, blocked

    /// The button label. Progress and the blocked state draw their own copy.
    var title: String? {
        switch self {
        case .get: "Get"
        case .update: "Update"
        case .reinstall: "Reinstall"
        case .progress, .blocked: nil
        }
    }

    var symbol: String? {
        switch self {
        case .get: "icloud.and.arrow.down"
        case .update, .reinstall: "arrow.clockwise"
        case .progress, .blocked: nil
        }
    }

    /// The button for an app you have. It always installs this build, whatever we think of it: Update if it's newer, Get
    /// if it's not a version of what you have, otherwise Reinstall. `versionOrder` is positive if this build is newer.
    static func resolve(versionOrder: Int, isSomethingElse: Bool = false) -> PageAction {
        if isSomethingElse { return .get }
        return versionOrder > 0 ? .update : .reinstall
    }
}
