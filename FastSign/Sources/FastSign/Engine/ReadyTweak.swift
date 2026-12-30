import Foundation

/// A tweak that comes with FastSign. Once it's on it's an AddedTweak like any other, just with a fixed ID, and its files
/// are inside FastSign (scripts/build-tweaks.sh).
enum ReadyTweak: String, CaseIterable, Identifiable {
    case filePicker = "FilePickerFixer"

    static let prefix = "fastsign."
    var id: String { Self.prefix + rawValue }
    var added: AddedTweak { AddedTweak(id: id, name: rawValue, file: rawValue + ".dylib") }

    static func isReady(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /// Where its files are. A folder that isn't there if this FastSign doesn't have it, so signing says it's missing.
    static func folder(_ id: String) -> URL {
        root.appendingPathComponent(String(id.dropFirst(prefix.count)), isDirectory: true)
    }

    private static var root: URL {
        #if os(iOS)
        Bundle.module.bundleURL.appendingPathComponent("ReadyTweaks", isDirectory: true)
        #else
        URL(fileURLWithPath: "FastSign/Sources/FastSign/ReadyTweaks", isDirectory: true)
        #endif
    }

    /// Whether an app with this ID needs the file picker fix. It's for a certificate that only covers another ID: iOS
    /// then knows the app by two names. True without a certificate, because then we can't tell.
    static func needsFilePicker(bundleID: String, applicationIdentifier: String?, team: String) -> Bool {
        guard let applicationIdentifier, !applicationIdentifier.isEmpty else { return true }
        let id = applicationIdentifier.hasPrefix(team + ".") ? String(applicationIdentifier.dropFirst(team.count + 1)) : applicationIdentifier
        return !id.contains("*") && id != bundleID
    }
}
