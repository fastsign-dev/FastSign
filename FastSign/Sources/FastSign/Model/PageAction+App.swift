import Foundation

extension AppModel {
    /// What the button does for this build. `choice`: go by the copy under the certificate's ID.
    func pageAction(for build: CatalogueBuild, choice: CertificateIDChoice? = nil) -> PageAction {
        if let current = session(for: build.bundleID), current.isRunning { return .progress }
        if isBusy { return .blocked }
        if isOwnFile(build.downloadURL, bundleID: build.bundleID) {
            return PageAction.resolve(versionOrder: VersionOrder.compare(build.version, SelfUpdateLive.runningVersion.short))
        }
        guard let app = choice.map({ certificateRecord($0.id) }) ?? record(for: build), isInstalled(record: app),
              choice.map({ recordMatchesApp(app, app: $0.app) }) ?? true else { return .get }
        let group = catalogue.group(for: build.groupKey)
        return PageAction.resolve(versionOrder: VersionOrder.compare(build.version, app.version),
                                  isSomethingElse: group?.isSomethingElse(build, than: app.version, variant: app.variant, tweak: app.tweak) == true)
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

    /// `choice`: the certificate ID the action was worked out for (installedChoice), if any.
    func perform(_ action: PageAction, build: CatalogueBuild, choice: CertificateIDChoice? = nil) {
        switch action {
        case .get, .update, .reinstall: get(build, using: choice)
        case .progress, .blocked: showInstallSheet = session != nil
        }
    }
}
