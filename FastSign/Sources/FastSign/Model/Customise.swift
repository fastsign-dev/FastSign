import SwiftUI
import UIKit

/// Why the Notifications row can't be switched on, in priority order.
enum NotificationBlock: Equatable {
    case changedBundleID, development, noPush

    var title: String {
        switch self {
        case .changedBundleID: "Notifications don't work with a changed bundle ID."
        case .development: "Development certificates can't get notifications."
        case .noPush: "This certificate doesn't include notifications."
        }
    }

    var message: String {
        switch self {
        case .changedBundleID: "Notifications only reach an app under its original bundle ID. Change it back to turn them on."
        case .development: "Use an ad hoc certificate to get notifications."
        case .noPush: "Its profile has no push entitlement, so notifications can't reach this app."
        }
    }
}

extension AppModel {
    // MARK: Remembered customisations

    /// What was picked for the app with this ID. Very old versions saved copies under the original's ID, so skip those.
    func customisation(for installedID: String) -> SignOptions {
        var options = rememberedOptions(for: installedID)
        if let id = options.bundleID, id.caseInsensitiveCompare(installedID) != .orderedSame {
            options.bundleID = nil
            options.secondCopy = false
            options.displayName = nil
        }
        return options
    }

    func isCustomised(_ originalID: String) -> Bool { customisation(for: originalID).isCustomised }

    func saveCustomisation(_ options: SignOptions, for installedID: String) {
        var saved = options
        saved.expectedSHA256 = nil
        saved.replacingCertificateApp = false
        let key = installedID.lowercased()
        let old = prefs.options[key]
        updatePrefs { $0.options[key] = saved.isCustomised ? saved : nil }
        if let icon = old?.iconID, icon != saved.iconID { deleteIconIfUnused(icon) }
        for tweak in old?.tweaks ?? [] where !saved.tweaks.contains(where: { $0.id == tweak.id }) { deleteTweakIfUnused(tweak.id) }
    }

    /// Reset to Original: the app installs as it came on the next Get.
    func resetCustomisation(_ originalID: String) {
        saveCustomisation(SignOptions(), for: originalID)
    }

    /// The editor closed: icons and tweaks picked there and saved nowhere go.
    func discardPicked(_ draft: CustomiseDraft) {
        draft.pickedIcons.forEach(discardIcon)
        draft.pickedTweaks.forEach(deleteTweakIfUnused)
    }

    func discardIcon(_ id: String) { deleteIconIfUnused(id) }

    private func deleteIconIfUnused(_ id: String) {
        guard !prefs.options.values.contains(where: { $0.iconID == id }),
              !library.contains(where: { $0.iconID == id }) else { return }
        #if DEBUG
        if lensFixture { return }
        #endif
        try? FileManager.default.removeItem(at: CustomIcon.folder(id))
    }

    private var usedTweaks: Set<String> {
        Set((Array(prefs.options.values) + library.compactMap(\.options)).flatMap { $0.tweaks.map(\.id) })
    }

    private func deleteTweakIfUnused(_ id: String) {
        guard !ReadyTweak.isReady(id), !usedTweaks.contains(id) else { return }
        #if DEBUG
        if lensFixture { return }
        #endif
        try? FileManager.default.removeItem(at: TweakPackage.folder(id))
    }

    /// At launch: tweaks no app has any more. An installed app keeps its old ones until it's installed again, and nobody
    /// is there to delete them then.
    func deleteOldTweaks() {
        let used = usedTweaks
        Task.detached(priority: .utility) {
            for id in (try? FileManager.default.contentsOfDirectory(atPath: TweakPackage.root.path)) ?? [] where !used.contains(id) {
                try? FileManager.default.removeItem(at: TweakPackage.folder(id))
            }
        }
    }

    // MARK: Install a Copy

    /// "YouTube 2" with "<id>.2", or the next free number. If you made one before but never installed it, you get its
    /// settings back.
    func newCopy(of originalID: String, name: String) -> (bundleID: String, name: String, remembered: SignOptions?) {
        var taken = Set(library.map { $0.installedBundleID.lowercased() })
        if let own = Bundle.main.bundleIdentifier { taken.insert(own.lowercased()) }
        taken.insert(originalID.lowercased())
        for _ in 0..<20 {
            let candidate = CopyNaming.next(bundleID: originalID, name: name, taken: taken)
            if candidate.bundleID.caseInsensitiveCompare(originalID) != .orderedSame, !engineHasApp(candidate.bundleID) {
                let pending = prefs.options[candidate.bundleID.lowercased()]
                return (candidate.bundleID, pending?.displayName ?? candidate.name, pending)
            }
            taken.insert(candidate.bundleID.lowercased())
        }
        return (originalID + ".copy", name + " 2", nil)
    }

    private func engineHasApp(_ id: String) -> Bool {
        #if DEBUG
        if lensFixture { return false }
        #endif
        return engine.isInstalled(bundleID: id)
    }

    func bundleIDProblem(_ draft: CustomiseDraft) -> CustomiseDraft.BundleIDProblem? {
        let id = draft.bundleID.trimmed
        guard CustomiseRules.isValidBundleID(id) else { return .characters }
        if let own = Bundle.main.bundleIdentifier, id.caseInsensitiveCompare(own) == .orderedSame { return .fastSign }
        if draft.isCopy, library.contains(where: { $0.installedBundleID.caseInsensitiveCompare(id) == .orderedSame }) {
            return .taken
        }
        return nil
    }

    func notificationBlock(_ draft: CustomiseDraft) -> NotificationBlock? {
        if draft.isCopy { return .changedBundleID }
        guard let certificate = certificate(for: draft.options) else { return nil }
        if certificate.kind == .development { return .development }
        if !certificate.grantedEntitlements.contains("aps-environment") { return .noPush }
        return nil
    }

    /// The draft as a duplicate, with what that duplicate was last saved with, if anything.
    func duplicate(_ draft: inout CustomiseDraft) {
        let copy = newCopy(of: draft.originalID, name: draft.originalName)
        draft.bundleID = copy.bundleID
        if let saved = copy.remembered {
            draft.adopt(saved, name: copy.name)
        } else if draft.name == draft.originalName || draft.name.trimmed.isEmpty {
            draft.suggestName(copy.name)
        }
    }

    /// If it ends up with the app's own ID, start from the app's saved settings, not the copy's.
    func settle(_ draft: inout CustomiseDraft) {
        guard !draft.isCopy else { return }
        let saved = customisation(for: draft.originalID)
        draft.adopt(saved, name: saved.displayName ?? draft.originalName)
    }

    /// Saves it under the ID it installs as, so a copy never changes the original.
    @discardableResult
    func commit(_ draft: CustomiseDraft) -> SignOptions {
        var draft = draft
        settle(&draft)
        let options = draft.signOptions()
        saveCustomisation(options, for: draft.isCopy ? draft.bundleID.trimmed : draft.originalID)
        discardPicked(draft)
        return options
    }

    /// Get / Get a Copy from the editor.
    func get(_ build: CatalogueBuild, draft: CustomiseDraft) {
        start(request(for: build, options: commit(draft)))
    }

    /// You've changed something since it was signed, so Get signs it again.
    func needsReapply(_ originalID: String) -> Bool {
        guard let app = record(for: originalID) else { return false }
        var signed = app.options ?? SignOptions()
        signed.expectedSHA256 = nil
        return differs(customisation(for: originalID), from: signed, on: app)   // remembered options never carry a hash
    }

    /// A 180 px preview of a saved icon, for the editor, the page and Library.
    static func iconPreview(_ id: String?) -> Data? {
        guard let id else { return nil }
        return try? Data(contentsOf: CustomIcon.folder(id).appendingPathComponent(CustomIcon.preview))
    }

    /// What the app looks like once it's installed: the icon you picked, or its own.
    static func icon(for request: InstallRequest) -> (url: URL?, data: Data?) {
        if let own = iconPreview(request.options.iconID) { return (nil, own) }
        return (request.iconURL, request.iconPNG)
    }
}

/// Turns a picked image into the PNGs an app needs. Not on the main actor.
enum CustomIconWriter {
    enum Failure: Error { case unreadable, couldNotSave }

    static func save(_ data: Data) async throws -> String {
        let svg = SVGIcon.isSVG(data)
        let drawn = svg ? await SVGIcon.draw(data, side: 1024) : nil
        return try await Task.detached(priority: .userInitiated) {
            guard let image = svg ? drawn : UIImage(data: data), let cgImage = image.cgImage ?? image.preparingForDisplay()?.cgImage else {
                throw Failure.unreadable
            }
            let id = UUID().uuidString.lowercased()
            let folder = CustomIcon.folder(id)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw Failure.couldNotSave
            }
            let source = UIImage(cgImage: cgImage, scale: 1, orientation: image.imageOrientation)
            let large = min(1024, max(180, min(cgImage.width, cgImage.height)))
            let behind = svg ? plate(for: source) : nil
            for (name, pixels) in CustomIcon.files.map({ ($0.name, $0.pixels) }) + [(CustomIcon.preview, 180), (CustomIcon.large, large)] {
                guard let png = render(source, pixels: pixels, plate: behind) else { throw Failure.couldNotSave }
                do { try png.write(to: folder.appendingPathComponent(name), options: .atomic) } catch { throw Failure.couldNotSave }
            }
            return id
        }.value
    }

    /// Most SVGs are only a symbol, often a black one, or a wide logo. Those get something behind them, like in the lists.
    private static func plate(for image: UIImage) -> UIColor? {
        let palette = IconPalette(image: image), size = image.size
        guard palette.wantsPlate || max(size.width, size.height) > 1.1 * min(size.width, size.height) else { return nil }
        return palette.dominant.brightness > 0.9 && palette.dominant.saturation < 0.1 ? .black : .white
    }

    /// Fills a square, with black behind it because iOS does that anyway. With a `plate` it all fits, with room around it.
    static func render(_ image: UIImage, pixels: Int, plate: UIColor? = nil) -> Data? {
        let side = CGFloat(pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = plate == nil ? max(side / size.width, side / size.height) : 0.8 * min(side / size.width, side / size.height)
        let width = size.width * scale, height = size.height * scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            (plate ?? .black).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
    }
}

#if DEBUG
/// For screenshots: `-FSLens customise`, `customise-more` (scrolled down), `customise-copy`, `customise-notifs-off` and
/// `customise-certificate`. The certificate is fake and nothing gets saved. `-FSLensApp <bundle ID>` picks another app.
extension AppModel {
    func openCustomiseLens(_ name: String) async {
        showOnboarding = false
        tab = .browse
        for _ in 0..<300 where !catalogue.groupsComplete { try? await Task.sleep(for: .milliseconds(100)) }
        let team = LensFixture.team
        let cert = Certificate(id: "lens-customise", name: "Apple Distribution: Alex Morgan (\(team))", teamID: team,
                               teamName: "Alex Morgan", kind: .adHoc, applicationIdentifier: "\(team).app.example.profile",
                               expires: Date.now.addingTimeInterval(212 * 86_400), deviceCount: 3, includesThisDevice: true,
                               grantedEntitlements: ["aps-environment", "com.apple.security.application-groups"],
                               appGroups: (1...5).map { "group.lens\($0)" }, revoked: false, checkedAt: .now)
        // A second one, so the Certificate row has something to pick.
        var second = cert
        second.id = "lens-second"
        second.teamName = "Sam Rivers"
        second.teamID = "SECOND0001"
        second.name = "Apple Distribution: Sam Rivers (SECOND0001)"
        second.applicationIdentifier = "SECOND0001.*"
        applyLibraryFixture(certificates: [cert, second], active: cert, library: [])
        let wanted = await lensAppID(default: "com.google.ios.youtube")
        guard let group = catalogue.group(for: wanted) ?? catalogue.picks.first.flatMap({ catalogue.group(for: $0.bundleID) }) else { return }
        if name == "customise-certificate" {
            let build = group.rowBuild
            let id = "app.example.profile"
            let app = lensApp(group, build: build, signer: cert, daysAgo: 3, installedID: id, originalID: group.id, secondCopy: true)
            applyLibraryFixture(certificates: [cert, second], active: cert, library: [app])
            installedBundles.insert(id)
        }
        customiseLens = name
        browsePath.append(AppRoute(groupKey: group.id))
    }
}
#endif
