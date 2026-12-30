import Foundation

extension AppModel {
    /// The page's action for the build shown, using the installed record's build identity.
    func pageAction(for build: CatalogueBuild, choice: CertificateIDChoice? = nil) -> PageAction {
        if let current = session(for: build.bundleID), current.isRunning { return .progress }
        if isBusy { return .blocked }
        let app: InstalledApp
        let reapply: Bool
        if let choice {
            guard let target = certificateRecord(choice.id), isInstalled(record: target),
                  recordMatchesApp(target, app: choice.app)
            else { return .get }
            app = target
            reapply = needsReapply(target, choice: choice, build: build)
        } else {
            guard let original = record(for: build), isInstalled(record: original) else { return .get }
            app = original
            reapply = needsReapply(build.bundleID)
        }
        let selected = PageBuildIdentity(variant: catalogue.variant(of: build),
                                         downloadURL: build.downloadURL, feedID: build.feedID)
        let group = catalogue.group(for: build.groupKey)
        let installed = installedIdentity(for: app, in: group)
        return PageAction.resolve(versionOrder: VersionOrder.compare(build.version, app.version),
                                  selected: selected, installed: installed,
                                  needsReapply: reapply,
                                  isSomethingElse: group?.isSomethingElse(build, than: app.version, variant: app.variant, tweak: app.tweak) == true,
                                  isFile: build.downloadURL.isFileURL)
    }

    /// The Library record for what this build installs. If the ID could be another app's, the record has to be for the
    /// right one.
    func record(for build: CatalogueBuild) -> InstalledApp? {
        guard let app = record(for: build.bundleID) else { return nil }
        if build.bundleIDInDoubt {
            // The catalogue may still be loading, so a missing group counts as its own key.
            let installed = app.group { catalogue.group(for: $0) }?.id ?? app.originalBundleID.lowercased()
            guard installed == catalogue.group(for: build.groupKey)?.id ?? build.groupKey else { return nil }
        }
        return app
    }

    /// Whether something's changed since you signed the copy with the certificate's ID. That always changes a few
    /// things by itself, so ignore those.
    private func needsReapply(_ app: InstalledApp, choice: CertificateIDChoice, build: CatalogueBuild) -> Bool {
        var signed = app.options ?? SignOptions()
        var remembered = customisation(for: build.bundleID)
        signed.expectedSHA256 = nil
        signed.replacingCertificateApp = false
        signed.certificateApp = nil
        if let id = signed.bundleID, id.caseInsensitiveCompare(choice.id) == .orderedSame {
            signed.bundleID = nil
        }
        signed.notifications = false
        remembered.expectedSHA256 = nil
        remembered.replacingCertificateApp = false
        remembered.certificateApp = nil
        remembered.bundleID = nil
        remembered.notifications = false
        return differs(remembered, from: signed, on: app)
    }

    /// `choice`: the certificate ID the action was worked out for (installedChoice), if any.
    func perform(_ action: PageAction, build: CatalogueBuild, choice: CertificateIDChoice? = nil) {
        switch action {
        case .get, .update, .reinstall: get(build, using: choice)
        case .open:
            if let choice, let app = certificateRecord(choice.id) { open(app) } else { open(build.bundleID) }
        case .progress, .blocked: showInstallSheet = session != nil
        }
    }

    /// The build you have installed, if the store still has it. Fills in what older records didn't save.
    private func installedIdentity(for app: InstalledApp, in group: AppGroup?) -> PageBuildIdentity {
        if let group, let url = app.downloadURL {
            let location = PageBuildIdentity.location(of: url)
            if let match = group.builds.first(where: {
                $0.version == app.version && PageBuildIdentity.location(of: $0.downloadURL) == location
            }) {
                return PageBuildIdentity(variant: catalogue.variant(of: match),
                                         downloadURL: match.downloadURL, feedID: match.feedID)
            }
        }
        let known = app.variant != nil || (app.importedIPA == nil && app.downloadURL != nil)
        return PageBuildIdentity(variant: app.variant, variantKnown: known, downloadURL: app.downloadURL)
    }
}
