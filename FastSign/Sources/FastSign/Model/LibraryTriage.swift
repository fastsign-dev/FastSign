import Foundation

/// Who signed an app, as far as we know. Apps stop opening when their own certificate ends, not the one you're using
/// now.
struct AppSigner: Hashable {
    /// The certificate's ID, or "unknown".
    var key: String
    /// The live certificate when FastSign still has it (revocation is only known then).
    var certificate: Certificate?
    var holder: String?
    var expires: Date?

    init(_ certificate: Certificate) {
        key = certificate.id
        self.certificate = certificate
        holder = Pass.holder(certificate)
        expires = certificate.expires
    }

    init(key: String, holder: String?, expires: Date?) {
        self.key = key
        certificate = nil
        self.holder = holder
        self.expires = expires
    }

    static let unknown = AppSigner(key: "unknown", holder: nil, expires: nil)

    enum State: Equatable {
        case fine
        /// Ends within PassStatus.endingDays.
        case ending(Date)
        case ended(Date)
        /// When FastSign learned of it (the certificate's last check), if known.
        case revoked(Date?)

        var isDead: Bool {
            switch self { case .ended, .revoked: true; default: false }
        }
    }

    func state(now: Date = .now) -> State {
        if let certificate, certificate.revoked == true { return .revoked(certificate.checkedAt) }
        guard let expires else { return .fine }
        if expires <= now { return .ended(expires) }
        if Fmt.days(until: expires, from: now) < PassStatus.endingDays { return .ending(expires) }
        return .fine
    }
}

/// Library sorted into apps that need something and apps that don't, by when they stop working.
struct LibraryTriage {
    struct Need: Identifiable {
        enum Kind: Int, Comparable {
            case updateKeepsData, updateClearsData, revoked, ended, ending
            static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }
        enum Action: Equatable {
            case update(CatalogueBuild, keepsData: Bool)
            case reinstall
        }
        var app: InstalledApp
        var kind: Kind
        var reason: String
        var action: Action?
        var signer: AppSigner
        var id: String { app.id }
        var isUpdateKeepingData: Bool {
            if case .update(_, true) = action { return true }
            return false
        }
        /// The old copy's from another team, so you'd have to delete it first and lose its data. Never make that the
        /// green button.
        var clearsData: Bool {
            switch action {
            case .update(_, let keeps): !keeps
            case .reinstall: !keepsData
            case nil: false
            }
        }
        /// Same team and App ID as the active certificate (AppModel.updateKeepsData).
        var keepsData = true
    }

    struct Group: Identifiable {
        var signer: AppSigner
        var apps: [InstalledApp]
        var id: String { signer.key }
    }

    var needs: [Need] = []
    var groups: [Group] = []
    /// Apps that aren't on the phone any more. Counted separately.
    var gone: [InstalledApp] = []
    /// How many apps each certificate signed.
    var counts: [String: Int] = [:]
    /// Names that more than one app has. Those show the version too.
    var sharedNames: Set<String> = []
    /// Only show headers if they say something.
    var showsGroupHeaders = false

    var isEmpty: Bool { needs.isEmpty && groups.isEmpty && gone.isEmpty }
}

extension AppModel {
    /// Works out who signed an app. If we saved it, easy. For older records, look at the certificates from the same
    /// team, and take one that worked back then. If several did, the active one, or whichever ends first. Otherwise we
    /// don't know.
    func signer(for app: InstalledApp) -> AppSigner {
        if let id = app.certificateID {
            if let certificate = certificates.first(where: { $0.id == id }) { return AppSigner(certificate) }
            if app.signerExpires != nil || app.signerName != nil {
                return AppSigner(key: id, holder: app.signerName, expires: app.signerExpires)
            }
        }
        guard let team = app.teamID else { return .unknown }
        let same = certificates.filter { $0.teamID == team }
        guard !same.isEmpty else { return .unknown }
        let valid = same.filter { $0.expires > app.installedAt }
        let pool = valid.isEmpty ? same : valid
        let usable = pool.filter(CertificateFan.usable)
        if let active = activeCertificate, usable.contains(where: { $0.id == active.id }) { return AppSigner(active) }
        let pick = (usable.isEmpty ? pool : usable).min { $0.expires < $1.expires }!
        return AppSigner(pick)
    }

    /// Apps per signing certificate id (the fan's "Ad hoc, 5 apps").
    var appCounts: [String: Int] {
        library.reduce(into: [:]) { counts, app in counts[signer(for: app).key, default: 0] += 1 }
    }

    /// The active certificate can sign right now.
    var activeCanSign: Bool {
        activeCertificate.map(CertificateFan.usable) ?? false
    }

    /// Sorts all of Library. First what needs something: updates that keep your data, updates that don't, revoked,
    /// expired, and ending within two weeks. The rest goes by certificate, whichever ends first.
    func libraryTriage(now: Date = .now) -> LibraryTriage {
        var triage = LibraryTriage()
        let active = activeCertificate
        var names: [String: Int] = [:]
        var byKey: [String: LibraryTriage.Group] = [:]
        let ledger = InstallLedger.all()
        // Newest install first inside a group.
        for app in library.sorted(by: { $0.installedAt > $1.installedAt }) {
            if !isInstalled(record: app) { triage.gone.append(app); continue }
            let signer = self.signer(for: app)
            triage.counts[signer.key, default: 0] += 1
            names[app.name.lowercased(), default: 0] += 1
            let state = signer.state(now: now)
            let signing = certificate(for: app)
            let canSign = canSign(app)
            let newer = canSign && !hidesUpdates(app) ? self.update(for: app) : nil
            let keeps = updateKeepsData(app, ledger: ledger)
            let need: LibraryTriage.Need? = {
                switch state {
                case .revoked(let on):
                    let when = on.map { " on " + Pass.shortDate($0) } ?? ""
                    let action = deadAction(app, update: newer, keeps: keeps, signer: signer)
                    return .init(app: app, kind: .revoked,
                                 reason: Self.withTeamNote("Stopped opening\(when). Its certificate was revoked", action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                case .ended(let on):
                    let action = deadAction(app, update: newer, keeps: keeps, signer: signer)
                    return .init(app: app, kind: .ended,
                                 reason: Self.withTeamNote("Stopped opening on \(Pass.shortDate(on)). Its certificate ended", action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                default: break
                }
                if let newer {
                    let ready = newer.isUnchecked
                        ? "Update in \(newer.sourceName). FastSign can't see if it's the same tweak" : "Update ready"
                    return .init(app: app, kind: keeps ? .updateKeepsData : .updateClearsData,
                                 reason: keeps ? ready + (newer.isUnchecked ? "" : ", keeps your data")
                                               : ready + ". Delete it first; that clears its data",
                                 action: .update(newer, keepsData: keeps), signer: signer, keepsData: keeps)
                }
                if case .ending(let end) = state {
                    // Reinstall only helps when the certificate it would use outlasts the app's own.
                    let outlasts = canSign && signing.map { $0.id != signer.key && $0.expires > end } == true
                    let action: LibraryTriage.Need.Action? = outlasts && canReinstall(app) ? .reinstall : nil
                    return .init(app: app, kind: .ending, reason: Self.withTeamNote(Self.stopsOpening(end, now: now), action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                }
                return nil
            }()
            if let need {
                triage.needs.append(need)
            } else {
                byKey[signer.key, default: .init(signer: signer, apps: [])].apps.append(app)
            }
        }
        triage.needs.sort { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            let endA = a.signer.expires ?? .distantFuture, endB = b.signer.expires ?? .distantFuture
            return endA != endB ? endA < endB : a.app.installedAt > b.app.installedAt
        }
        triage.groups = byKey.values.sorted { a, b in
            let endA = a.signer.expires ?? .distantFuture, endB = b.signer.expires ?? .distantFuture
            if endA != endB { return endA < endB }
            return (a.signer.holder ?? "", a.signer.key) < (b.signer.holder ?? "", b.signer.key)
        }
        triage.sharedNames = Set(names.filter { $0.value > 1 }.keys)
        triage.showsGroupHeaders = triage.groups.count > 1
            || (triage.groups.first.map { $0.signer.key != active?.id } ?? false)
        return triage
    }

    /// The app's dead. Offer Update if there's one, since that signs it again anyway, otherwise Reinstall. Nothing if
    /// we don't have a certificate that works.
    private func deadAction(_ app: InstalledApp, update: CatalogueBuild?, keeps: Bool,
                            signer: AppSigner) -> LibraryTriage.Need.Action? {
        guard canSign(app), certificate(for: app)?.id != signer.key else { return nil }
        if let update { return .update(update, keepsData: keeps) }
        return canReinstall(app) ? .reinstall : nil
    }

    /// The old copy is from another team, so say it has to be deleted first and that its data goes with it.
    static func withTeamNote(_ reason: String, _ action: LibraryTriage.Need.Action?, _ keeps: Bool) -> String {
        guard action != nil, !keeps else { return reason }
        return reason + ". Delete it first; that clears its data"
    }

    /// "Stops opening today", "tomorrow" or "in 6 days". Goes by the calendar, so 11 pm tomorrow is still tomorrow.
    static func stopsOpening(_ end: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: end)).day ?? 0
        switch days {
        case ...0: return "Stops opening today"
        case 1: return "Stops opening tomorrow"
        default: return "Stops opening in \(days) days"
        }
    }

    // MARK: Hide Updates

    /// By the ID it's installed as, so a copy has its own, and a reinstall changes nothing.
    func hidesUpdates(_ app: InstalledApp) -> Bool { prefs.hiddenUpdates.contains(app.installedBundleID.lowercased()) }

    func hideUpdates(_ app: InstalledApp, _ hide: Bool) {
        let id = app.installedBundleID.lowercased()
        updatePrefs { if hide { $0.hiddenUpdates.insert(id) } else { $0.hiddenUpdates.remove(id) } }
    }

    // MARK: Reinstall

    /// The same app again, signed with the active certificate. Uses the store's build if it still has it, otherwise the
    /// old link. nil if it came from a file.
    func reinstallRequest(for app: InstalledApp) -> InstallRequest? {
        // Its own remembered customisation: the original's under its ID, a copy's under the copy's.
        var options = choices(for: app)
        options.certificateApp = app.options?.certificateApp
        options.secondCopy = app.secondCopy
        let sameID = app.installedBundleID.caseInsensitiveCompare(app.originalBundleID) == .orderedSame
        options.bundleID = sameID ? nil : app.installedBundleID
        if let group = catalogue.group(for: app) {
            let sameVersion = group.builds.filter { $0.version == app.version }
            if let build = sameVersion.first(where: { catalogue.variant(of: $0) == app.variant }) ?? sameVersion.first {
                // Its own ID after all, so no copy to keep apart: its own name and settings.
                if app.mislisted, build.bundleID.caseInsensitiveCompare(app.installedBundleID) == .orderedSame {
                    return request(for: build)
                }
                let original = request(for: build, options: SignOptions()).title
                options.displayName = CopyNaming.reinstall(remembered: options.displayName, installed: app.name, original: original)
                return request(for: build, options: options)
            }
        }
        // Outside the catalogue only a copy is known to go by another name than the app's own.
        options.displayName = CopyNaming.reinstall(remembered: options.displayName, installed: app.name,
                                                   original: sameID && !app.secondCopy ? app.name : nil)
        let source: AppSource
        if let url = app.downloadURL {
            source = .remote(url)
        } else if let kept = ImportedIPA.file(app.importedIPA) {
            source = .local(kept)      // imported from Files, and the original IPA is still kept
        } else {
            return nil
        }
        return InstallRequest(source: source, title: options.displayName ?? app.name, subtitle: app.variant, bundleID: app.originalBundleID,
                              version: app.version, sizeBytes: app.sizeBytes, iconURL: app.iconURL, iconPNG: app.iconPNG,
                              sourceName: app.sourceName, downloadURL: app.downloadURL, options: options, app: app.canonicalBundleID)
    }

    /// Updates this exact copy, not the original.
    func update(_ app: InstalledApp, to build: CatalogueBuild) {
        let ownID = app.mislisted && build.bundleID.caseInsensitiveCompare(app.installedBundleID) == .orderedSame
        guard app.secondCopy, !ownID else { return get(build) }
        var options = choices(for: app)
        options.bundleID = app.installedBundleID
        options.certificateApp = app.options?.certificateApp
        options.secondCopy = true
        options.notifications = false
        if options.displayName == nil { options.displayName = app.name }
        start(request(for: build, options: options))
    }

    func canReinstall(_ app: InstalledApp) -> Bool {
        app.downloadURL != nil || ImportedIPA.file(app.importedIPA) != nil
            || catalogue.group(for: app)?.builds.contains { $0.version == app.version } == true
    }

    func reinstall(_ app: InstalledApp) {
        guard let request = reinstallRequest(for: app) else { return }
        start(request)
    }

    /// The app's page in Discover (catalogue apps only).
    func showInBrowse(_ app: InstalledApp) {
        tab = .browse
        pendingAppBundleID = catalogue.group(for: app)?.id ?? app.originalBundleID
    }
}
