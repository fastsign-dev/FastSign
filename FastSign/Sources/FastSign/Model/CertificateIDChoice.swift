import Foundation

struct CertificateIDChoice: Equatable {
    let id: String
    let team: String
    let profile: String?
    let app: String
    let certificate: String
    /// It's known to help this app, so its page has the switch as well.
    let suggested: Bool
}

extension AppModel {
    /// `options`: the choices being made in Customise, else the remembered ones.
    func certificateChoice(for build: CatalogueBuild, options: SignOptions? = nil) -> CertificateIDChoice? {
        guard let cert = certificate(for: options ?? customisation(for: build.bundleID)),
              let id = CertificateIDPolicy.target(cert.applicationIdentifier, team: cert.teamID),
              id.lowercased() != build.bundleID.lowercased() else { return nil }
        return CertificateIDChoice(id: id, team: cert.teamID, profile: cert.profileUUID,
                                   app: build.groupKey, certificate: cert.id,
                                   suggested: CertificateIDPolicy.suggested(app: build.groupKey, feedID: build.feedID,
                                                                            flag: build.facts?.suggestCertificateID,
                                                                            imported: build.downloadURL.isFileURL))
    }

    /// The certificate's ID, if that's the only copy you have. Then the button is about that copy, and you don't
    /// have to turn the switch on every time.
    func installedChoice(for build: CatalogueBuild, options: SignOptions? = nil) -> CertificateIDChoice? {
        guard let choice = certificateChoice(for: build, options: options), let copy = certificateRecord(choice.id),
              isInstalled(record: copy), recordMatchesApp(copy, app: choice.app),
              copy.teamID == nil || copy.teamID == choice.team,
              // Someone who typed the ID in made a copy, with its own name and tweaks. Leave that one to Library.
              choice.suggested || copy.options?.certificateApp != nil else { return nil }
        if let own = record(for: build), own.installedBundleID != copy.installedBundleID, isInstalled(record: own) { return nil }
        return choice
    }

    func certificateRecord(_ id: String) -> InstalledApp? {
        library.first { $0.installedBundleID.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Whether a record is for this app. Also finds it under other IDs, and older records.
    func recordMatchesApp(_ record: InstalledApp, app: String) -> Bool {
        let wanted = catalogue.group(for: app)?.id.lowercased() ?? app.lowercased()
        // Only the one we're sure about. The others can be the source's, and that might be another app.
        let id = (record.options?.certificateApp ?? record.canonicalBundleID ?? record.originalBundleID).lowercased()
        return id == wanted || (catalogue.group(for: id)?.id.lowercased() ?? id) == wanted
    }

    func certificateStatus(id: String, app: String, team: String) -> CertificateIDPolicy.Status {
        let record = certificateRecord(id)
        let copy = Workspace.copy(id)
        let seen = record.map(isInstalled(record:)) ?? false
        // If it has a scheme and doesn't answer, it's been deleted and the ID is free again.
        let gone = record?.checkScheme != nil && !seen
        // No record means we don't know who has it. That's not the same as someone else having it.
        let owner = gone ? nil : record.map { recordMatchesApp($0, app: app) }
        return CertificateIDPolicy.status(id: id, ownID: Bundle.main.bundleIdentifier,
            installed: copy.installed, knownOwner: owner,
            sameTeam: record?.teamID == team && (copy.teamID == nil || copy.teamID == team), seen: seen)
    }

    func get(_ build: CatalogueBuild, using choice: CertificateIDChoice?) {
        guard let choice else { return get(build) }
        guard choice == certificateChoice(for: build) else {
            certificateIDError = "The signing profile changed. Choose the certificate ID again."
            return
        }
        var options = customisation(for: build.bundleID)
        options.bundleID = choice.id
        options.certificateApp = choice.app
        options.notifications = false
        start(request(for: build, options: options))
    }
}
