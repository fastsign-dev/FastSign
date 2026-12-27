import Foundation

/// What you're changing in Customise. Install a Copy uses it too, just with another bundle ID.
struct CustomiseDraft: Equatable {
    var originalID: String
    var originalName: String
    var originalVersion: String
    var name: String
    var bundleID: String
    var version: String
    var iconID: String?
    /// The switches. The name, bundle ID and icon in here don't count, the fields above do.
    var options: SignOptions
    /// What was in the fields before you touched them. If you switch between the app and a copy, we keep what you typed
    /// and swap the rest.
    private var untouched: Untouched
    /// Icons picked while this editor is open. Whichever isn't saved in the end is deleted.
    var pickedIcons: [String] = []
    /// The same for tweaks.
    var pickedTweaks: [String] = []
    /// A picked image is still being read. Saving now would keep the old icon.
    var savingIcon = false

    private struct Untouched: Equatable {
        var name: String
        var version: String
        var iconID: String?
        var options: SignOptions
    }

    var isCopy: Bool { bundleID.trimmed.caseInsensitiveCompare(originalID) != .orderedSame }

    init(originalID: String, originalName: String, originalVersion: String, remembered: SignOptions) {
        self.originalID = originalID
        self.originalName = originalName
        self.originalVersion = originalVersion
        name = remembered.displayName ?? originalName
        bundleID = remembered.bundleID ?? originalID
        version = remembered.version ?? originalVersion
        iconID = remembered.iconID
        options = remembered
        untouched = Untouched(name: name, version: version, iconID: iconID, options: remembered)
    }

    /// Continues from another app's saved settings. Anything edited here stays as edited.
    mutating func adopt(_ saved: SignOptions, name savedName: String) {
        let start = Untouched(name: savedName, version: saved.version ?? originalVersion, iconID: saved.iconID, options: saved)
        if name.trimmed.isEmpty || name == untouched.name { name = start.name }
        if version == untouched.version { version = start.version }
        if iconID == untouched.iconID { iconID = start.iconID }
        func follow<Value: Equatable>(_ setting: WritableKeyPath<SignOptions, Value>) {
            if options[keyPath: setting] == untouched.options[keyPath: setting] { options[keyPath: setting] = saved[keyPath: setting] }
        }
        follow(\.removeExtensions)
        follow(\.fileSharing)
        follow(\.proMotion)
        follow(\.gameMode)
        follow(\.liquidGlassOff)
        follow(\.keepURLSchemes)
        follow(\.notifications)
        follow(\.certificateID)
        follow(\.tweaks)
        untouched = start
    }

    /// A name we made up for the copy. Goes away with the copy, unless you changed it.
    mutating func suggestName(_ suggestion: String) {
        name = suggestion
        untouched.name = suggestion
    }

    /// What gets saved and signed. If you didn't touch it, it's nil and the app keeps its own.
    func signOptions() -> SignOptions {
        var signed = options
        let newName = name.trimmed, newVersion = version.trimmed
        signed.displayName = newName.isEmpty || newName == originalName ? nil : newName
        signed.version = newVersion.isEmpty || newVersion == originalVersion ? nil : newVersion
        signed.iconID = iconID
        signed.bundleID = isCopy ? bundleID.trimmed : nil
        signed.secondCopy = isCopy
        signed.expectedSHA256 = nil
        // A copy can't get notifications; only the original keeps its URL schemes.
        if isCopy { signed.notifications = false } else { signed.keepURLSchemes = true }
        return signed
    }

    enum BundleIDProblem: Equatable { case characters, fastSign, taken }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension CustomiseDraft {
    /// Only check the version if you changed it. The one from the store can be "1.1.0-beta.8", and that shouldn't stop
    /// you from saving.
    var versionOK: Bool {
        let edited = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited == originalVersion || CustomiseRules.isValidVersion(edited)
    }
}
