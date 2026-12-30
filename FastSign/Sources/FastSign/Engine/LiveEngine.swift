import Foundation
import os
import Observation
import UIKit

/// Errors from importIPA / inspect, phrased as cause + one action.
struct EngineError: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}

/// The real engine, all on this iPhone. It only goes online to download the app, to ask Apple about the certificate,
/// and for the manifest.
@MainActor
@Observable
final class LiveEngine: SigningEngine {
    private(set) var certificates: [Certificate] = []
    private var activeID: String?

    var activeCertificate: Certificate? {
        certificates.first { $0.id == activeID } ?? certificates.first
    }

    private func certificate(_ id: String?) -> Certificate? {
        certificates.first { $0.id == id } ?? activeCertificate
    }

    @ObservationIgnored private let store = CertificateStore.shared
    @ObservationIgnored private var current: InstallRun?
    /// Set by the run once the app is signed (Contract: lastReceipt).
    @ObservationIgnored private(set) var lastReceipt: InstallReceipt?
    @ObservationIgnored private var lastRun: InstallRun?
    var lastAttempt: InstallAttempt? { lastRun?.attempt }
    /// The Imports/<uuid> folder the current Get reads, kept when newer imports clear old ones.
    @ObservationIgnored private var importInUse: String?
    /// Imports that Library still needs for Reinstall. nil until the app tells us.
    @ObservationIgnored private var keptImports: Set<String>?
    @ObservationIgnored private static let activeKey = "engine.activeCertificate"

    init() {
        certificates = store.loadAll().sorted { $0.expires > $1.expires }
        activeID = UserDefaults.standard.string(forKey: Self.activeKey)
        Self.cleanStaleWork()
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            BurrowDesk.shared.clear()
        }
    }

    // MARK: - Certificates

    /// The whole import: read the files, find the pairs, ask Apple about them, pick one and save it. Doesn't throw, the
    /// sheet gets a result either way.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult {
        let store = self.store
        let existing = certificates
        let device = DeviceContext.current
        let storePassword = CertificateImporter.newStorePassword()
        func problem(_ kind: CertificateImportProblem.Kind, file: String? = nil) -> CertificateImportResult {
            .problem(CertificateCopy.problem(kind, file: file, date: nil, found: .init()))
        }

        // 1. Files, read now, inside the coordinator.
        let picked = await Task.detached(priority: .userInitiated) { CertificateImporter.read(request.files) }.value
        if let file = picked.tooLarge { return problem(.tooLarge, file: file) }
        if let file = picked.unreadable { return problem(.unreadableFile, file: file) }
        var files = picked.files
        var linkPasswords: [String] = []

        // 2. Links. The files have to be in the link itself, so a link can never make us download something. Same
        //    limits as for files.
        for (index, url) in request.links.enumerated() {
            switch CertificateLink.parse(url) {
            case .inline(let p12, let profile, let password):
                files += [IntakeFile(path: "link \(index + 1)/certificate.p12", data: p12),
                          IntakeFile(path: "link \(index + 1)/profile.mobileprovision", data: profile)]
                linkPasswords.append(password)
            case nil: return problem(.linkInvalid)
            }
        }

        // 3. Unlock and pair, off the main actor (PBKDF2 and RC2 tries add up).
        let (allFiles, passwords) = (files, linkPasswords)
        let analysis = await Task.detached(priority: .userInitiated) {
            CertificateIntake.analyse(CertificateIntake.gather(allFiles, linkPasswords: passwords),
                                      typed: request.password, known: request.passwords, exportPassword: storePassword)
        }.value

        // 4. Ask Apple about all of them before picking one, because a revoked one should never win.
        var seen = Set<String>()
        let leaves = analysis.pairs.map(\.identity).filter { seen.insert($0.info.sha256).inserted }
            .map { (sha256: $0.info.sha256, leaf: $0.leafDER, issuer: $0.issuerDER) }
        let revocation = leaves.isEmpty ? [:] : await RevocationCheck.check(leaves)
        let context = CertificateIntake.Context(now: Date(), device: device, revocation: revocation)

        // 5. Pick and save. If several are just as good, add them all, the best one first.
        var decision = CertificateIntake.decide(analysis, context, choice: request.choice, skipLocked: request.skipLocked)
        if case .choose(let candidates, _) = decision, let pick = candidates.first(where: \.recommended) ?? candidates.first {
            decision = CertificateIntake.decide(analysis, context, choice: pick.id, skipLocked: request.skipLocked)
        }
        switch decision {
        case .problem(let problem): return .problem(problem)
        case .choose(let candidates, let found): return .choose(candidates, found)
        case .ready(let pair, let found, var notes, let alternatives):
            // The sheet was closed or cancelled while this ran: save nothing.
            if Task.isCancelled { return problem(.couldNotSave) }
            let cert = CertificateIntake.certificate(pair, ctx: context)
            let saved: CertificateImporter.Saved
            do {
                saved = try await Task.detached(priority: .userInitiated) {
                    try CertificateImporter.save(pair, cert: cert, storePassword: storePassword, existing: existing,
                                                 store: store)
                }.value
            } catch {
                return .problem(CertificateCopy.problem(.couldNotSave, file: nil, date: nil, found: found))
            }
            let (final, outcome): (Certificate, CertificateImportReport.Outcome) = switch saved {
            case .added(let new): (new, .added)
            case .alreadyAdded(let existing): (existing, .alreadyAdded)
            case .profileUpdated(let updated): (updated, .profileUpdated)
            }
            // They cancelled while it was saving. Take it out again if it's new. If it was already there, leave it.
            if Task.isCancelled, outcome == .added {
                store.remove(final.id)
                return problem(.couldNotSave)
            }
            keep(final)
            if activeID == nil || !certificates.contains(where: { $0.id == activeID }) { setActive(final) }

            let extras = CertificateIntake.extras(analysis, context, besides: pair)
            let (alsoAdded, unsaved) = await addExtras(extras, context, storePassword: storePassword)
            certificates.sort { $0.expires > $1.expires }
            let inLibrary = Set(([pair] + extras).filter { !unsaved.contains($0.id) }.map(\.identity.info.sha256))
            notes = CertificateIntake.importNotes(notes, alsoAdded: alsoAdded.count,
                                                  leftOut: CertificateIntake.leftOut(analysis, context, saved: inLibrary))
            return .ready(final, CertificateImportReport(outcome: outcome, notes: notes, alternatives: alternatives,
                                                         found: found, alsoAdded: alsoAdded))
        }
    }

    /// The others from the same zip. They get saved but not used. One that doesn't save doesn't fail the import, this
    /// is about the one that got picked, but it comes back in `unsaved` (pair IDs) so the notes can name it.
    private func addExtras(_ pairs: [CertificateIntake.Pair], _ context: CertificateIntake.Context,
                           storePassword: String) async -> (added: [Certificate], unsaved: Set<String>) {
        let store = self.store
        var added: [Certificate] = []
        var unsaved = Set<String>()
        for pair in pairs {
            guard !Task.isCancelled else { unsaved.insert(pair.id); continue }
            let cert = CertificateIntake.certificate(pair, ctx: context)
            let known = certificates
            let saved = try? await Task.detached(priority: .userInitiated) {
                try CertificateImporter.save(pair, cert: cert, storePassword: storePassword, existing: known, store: store)
            }.value
            switch saved {
            case .added(let stored), .profileUpdated(let stored):
                keep(stored)
                added.append(stored)
            case .alreadyAdded: continue
            case nil: unsaved.insert(pair.id)
            }
        }
        return (added, unsaved)
    }

    /// Adds it to the list, or replaces the old one, and asks Apple about it if we haven't yet.
    private func keep(_ certificate: Certificate) {
        certificates.removeAll { $0.id == certificate.id }
        certificates.append(certificate)
        if certificate.revoked == nil { Task { _ = await self.checkRevocation(certificate) } }
    }

    func setActive(_ certificate: Certificate) {
        activeID = certificate.id
        UserDefaults.standard.set(certificate.id, forKey: Self.activeKey)
    }

    func remove(_ certificate: Certificate) {
        store.remove(certificate.id)
        certificates.removeAll { $0.id == certificate.id }
        if activeID == certificate.id {
            activeID = certificates.first?.id
            UserDefaults.standard.set(activeID, forKey: Self.activeKey)
        }
    }

    /// When preflight last asked Apple about each certificate, answered or not.
    @ObservationIgnored private var revocationTried: [String: Date] = [:]

    /// OCSP straight to Apple. Best effort: nil means unknown (Engine/Revocation.swift).
    func checkRevocation(_ certificate: Certificate) async -> Certificate {
        var cert = certificates.first { $0.id == certificate.id } ?? certificate
        let paths = store.paths(cert.id)
        guard let leaf = try? Data(contentsOf: paths.leaf) else { return cert }
        let result = await RevocationCheck.check(leaf: leaf, issuer: try? Data(contentsOf: paths.issuer), timeout: 8)
        guard result.revoked != nil else { return cert }
        cert.revoked = result.revoked
        cert.checkedAt = Date()
        // Apple's answer is about the certificate, so it holds for every profile stored with it.
        for index in certificates.indices where certificates[index].leafID == cert.leafID {
            certificates[index].revoked = cert.revoked
            certificates[index].checkedAt = cert.checkedAt
            try? store.saveMeta(certificates[index])
        }
        return certificates.first { $0.id == cert.id } ?? cert
    }

    /// The profile saved with a certificate, nil when it's missing or unreadable.
    private func storedProfile(_ cert: Certificate) -> ProvisioningProfile? {
        (try? Data(contentsOf: store.paths(cert.id).profile)).flatMap { try? ProvisioningProfile(data: $0) }
    }

    // MARK: - Apps

    static var importsDir: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Imports", isDirectory: true)
    }

    func importIPA(_ url: URL) async throws -> (local: URL, inspection: AppInspection) {
        let dir = Self.importsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var keep: Set<String> = [dir.lastPathComponent]
        if let importInUse { keep.insert(importInUse) }
        keep.formUnion(keptImports ?? [])
        let imports = Self.importsDir
        let local: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            // Imports nothing can use any more go first, so they never add up.
            LibraryStorage.pruneImports(imports, keeping: keep, olderThan: LibraryStorage.importGrace)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var name = url.lastPathComponent
            if !name.lowercased().hasSuffix(".ipa") { name = (name as NSString).deletingPathExtension + ".ipa" }
            let dest = dir.appendingPathComponent(name)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // One copy at a time, retried when the provider is busy.
            do {
                try await LibraryStorage.copyIn(to: dest) { dest in
                    var copyError: Error?
                    var coordinationError: NSError?
                    // copyItem clones on APFS, so even big IPAs copy instantly when they're on the same volume.
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readURL in
                        do { try FileManager.default.copyItem(at: readURL, to: dest) } catch { copyError = error }
                    }
                    if let error = copyError ?? coordinationError { throw error }
                    if !FileManager.default.fileExists(atPath: dest.path) { throw CocoaError(.fileReadNoSuchFile) }
                }
            } catch {
                try? fm.removeItem(at: dir)
                throw EngineError(message: "Couldn't read \(url.lastPathComponent). Choose the file again.")
            }
            CertificateImporter.removeInboxCopy(url)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = dir
            try? folder.setResourceValues(values)
            return dest
        }.value
        // Signing can start with the hashes while the file is being read and its page opens.
        if BurrowSigner.enabled { Task.detached(priority: .userInitiated) { _ = try? BurrowDesk.shared.open(local) } }
        do {
            return (local, try await inspect(local))
        } catch {
            BurrowDesk.shared.close(local)
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    func inspect(_ localIPA: URL) async throws -> AppInspection {
        try await Task.detached(priority: .userInitiated) {
            do { return try AppInspector.inspect(ipa: localIPA) } catch let error as AppInspector.InspectError {
                throw EngineError(message: error.errorDescription ?? "This file isn't a valid IPA. Download it again.")
            } catch {
                throw EngineError(message: "This file isn't a valid IPA. Download it again.")
            }
        }.value
    }

    // MARK: - Preflight

    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String,
                   certificateID: String?) async -> [PreflightCheck] {
        var checks: [PreflightCheck] = []
        func add(_ id: String, _ label: String, _ value: String, _ level: PreflightCheck.Level, _ detail: String? = nil) {
            checks.append(PreflightCheck(id: id, label: label, value: value, level: level, detail: detail))
        }

        // Start the network checks now, read them at the end.
        async let reachable = Self.manifestReachable()
        var cert = certificate(certificateID)
        if let due = cert, RevocationCheck.due(checkedAt: due.checkedAt, triedAt: revocationTried[due.id]) {
            revocationTried[due.id] = Date()
            cert = await checkRevocation(due)
        }

        guard let cert else {
            add("cert.none", "Certificate", "None", .blocker, "There's no certificate to sign with. Add one in Library.")
            return checks
        }
        let profile = storedProfile(cert)

        // Expiry
        let days = Int(floor(cert.expires.timeIntervalSinceNow / 86_400))
        if cert.expires < Date() {
            add("cert.expiry", "Expires", "Expired", .blocker, "This certificate has expired. Add a new one in Library.")
        } else if days < 7 {
            add("cert.expiry", "Expires", days < 1 ? "Today" : "\(days) days", .warning,
                "This certificate expires soon and apps signed with it will stop opening. Get a new one before then.")
        } else {
            add("cert.expiry", "Expires", "\(days) days", .ok)
        }

        // Revocation
        switch cert.revoked {
        case true?:
            add("cert.revoked", "Status", "Revoked", .blocker, "Apple has revoked this certificate, so iOS won't open apps signed with it. Add a new one in Library.")
        case false?:
            add("cert.revoked", "Status", "Valid", .ok)
        case nil:
            add("cert.revoked", "Status", "Not checked", .info, "Apple's revocation check didn't answer. FastSign will still try to install.")
        }

        // Type and Developer Mode
        let typeName: String
        switch cert.kind {
        case .development: typeName = "Development"
        case .adHoc: typeName = "Ad hoc"
        case .enterprise: typeName = "Enterprise"
        case .appStore: typeName = "App Store"
        case .unknown: typeName = "Unknown"
        }
        if cert.kind == .development || cert.kind == .adHoc {
            // FastSign itself running from a device-listed profile means Developer Mode is already on.
            if ProvisioningProfile.own?.needsDeveloperMode == true {
                add("cert.type", "Type", typeName, .ok)
            } else {
                add("cert.type", "Type", typeName, .info,
                    "Apps signed with this certificate need Developer Mode. Turn it on in Settings, Privacy & Security.")
            }
        } else {
            add("cert.type", "Type", typeName, .ok)
        }

        // This device: worked out live from the stored profile, not the value saved at import.
        let includes = profile?.includesThisDevice() ?? cert.includesThisDevice
        FSLog.engine.notice("device check: own=\(ProvisioningProfile.own?.devices.count ?? -1, privacy: .public) ownAll=\(ProvisioningProfile.own?.provisionsAllDevices ?? false, privacy: .public) cert=\(profile?.devices.count ?? -1, privacy: .public) saved=\(String(describing: cert.includesThisDevice), privacy: .public) live=\(String(describing: includes), privacy: .public) overlap=\(Set(ProvisioningProfile.own?.devices ?? []).intersection(profile?.devices ?? []).count, privacy: .public)")
        switch includes {
        case true?: add("cert.device", "This \(Device.name)", "Included", .ok)
        case false?: add("cert.device", "This \(Device.name)", "Not included", .blocker,
                         "This certificate was made for other devices, so apps signed with it won't install here.")
        case nil: add("cert.device", "This \(Device.name)", "Unknown", .info, "FastSign can't tell if this \(Device.name) is in the profile.")
        }

        // App
        if let inspection, inspection.encrypted {
            if let warning = inspection.encryptionWarning { add("app.encrypted", "Encryption", "Encrypted", .warning, warning) }
            if let removal = EncryptedCode.removal(encryptedParts: inspection.encryptedParts ?? []) {
                // Calm: nothing to do, the app installs without them (the done screen says it again).
                let count = removal.names.count
                add("app.encryptedExtensions", "Encryption", count == 1 ? "1 extension encrypted" : "\(count) extensions encrypted", .info, removal.preflight)
            }
        } else if inspection != nil {
            add("app.encrypted", "Encryption", "Decrypted", .ok)
        }

        let minOS = inspection?.minimumOS ?? minimumOS ?? ""
        if !minOS.isEmpty {
            let device = UIDevice.current.systemVersion
            if AppInspector.compareVersions(minOS, device) > 0 {
                add("app.minOS", "Needs iOS", minOS, .blocker, "This app needs iOS \(minOS) and this \(Device.name) has \(device). Update iOS or pick an older version.")
            } else if let built = inspection?.builtForOS, AppInspector.compareVersions(built, device) > 0 {
                add("app.minOS", "Made for iOS", built, .warning, "This app's code was made for iOS \(built) and this \(Device.name) has \(device), so it may not open.")
            } else {
                add("app.minOS", "Needs iOS", minOS, .ok)
            }
        }

        // An iPad-only app on an iPhone, or capabilities this device can't have.
        if let fit = AppInspector.deviceFit(family: inspection?.deviceFamily, capabilities: inspection?.requiredCapabilities,
                                            arm64: inspection?.arm64, isPad: Device.isPad) {
            add("app.device", "Made for", fit.value, fit.blocker ? .blocker : .warning, fit.detail)
        }

        // With a profile for one App ID, the app still keeps its own bundle ID.
        let finalID = inspection?.bundleID ?? bundleID
        add("app.bundleID", "Bundle ID", finalID, .ok)

        if let extensions = inspection?.extensions, !extensions.isEmpty {
            add("app.extensions", "Extensions", "\(extensions.count)", .ok)
        }

        if let injected = inspection?.injectedLibraries, !injected.isEmpty {
            add("app.injected", "Tweaks", "\(injected.count)", .info,
                "Includes \(injected.prefix(3).joined(separator: ", "))\(injected.count > 3 ? " and more" : "").")
        }

        // Our own list first, because iOS 27 might not tell us about another team's copy.
        let copy = Workspace.copy(finalID)
        switch copy.installed {
        case true?:
            if let team = copy.teamID, !team.isEmpty, team != cert.teamID {
                add("app.installed", "Installed", copy.version ?? "Yes", .warning, Self.otherTeamDetail)
            } else if InstallLedger.changesAppID(finalID, to: cert) {
                add("app.installed", "Installed", copy.version ?? "Yes", .warning, Self.otherAppIDDetail)
            } else {
                add("app.installed", "Installed", copy.version ?? "Yes", .ok)
            }
        case false?: add("app.installed", "Installed", "No", .ok)
        case nil: break   // can't tell on this iOS; the UI adds what Library knows (AppModel.libraryChecks)
        }

        // Is there enough space? `sizeBytes` is the IPA's size from the store. For an imported file we know the real
        // size. SignPipeline checks again later, with exact numbers.
        let local = inspection != nil && sizeBytes == inspection?.sizeBytes
        let streamed = BurrowSigner.goesFirst
        let plan = local ? SpacePlan.estimate(ipaBytes: nil, unpackedBytes: inspection?.sizeBytes, keepsIPA: true, streamed: streamed)
            : SpacePlan.estimate(ipaBytes: sizeBytes, unpackedBytes: inspection?.sizeBytes, keepsIPA: false, streamed: streamed)
        if let plan, let free = Self.freeSpace() {
            let onDisk = local ? plan.ipa : 0
            if free < plan.needFree(onDisk: onDisk) {
                add("device.space", "Free space", SpacePlan.format(free), .blocker, plan.shortfallMessage(free: free, onDisk: onDisk))
            } else {
                add("device.space", "Free space", SpacePlan.format(free), .ok)
            }
        }

        switch await reachable {
        case .ok: add("server.reachable", "Install server", "Reachable", .ok)
        case .offline: add("server.reachable", "Internet", "Offline", .blocker, "Connect to Wi-Fi or mobile data to install apps.")
        case .blocked:
            add("server.reachable", "Install server", "Unreachable", .blocker,
                "Apple's install prompt needs FastSign's install server, and it can't be reached. A VPN or DNS filter may be blocking it.")
        }
        return checks
    }

    /// Said before Install when another developer's copy is on the iPhone.
    static let otherTeamDetail = "A copy from another developer is installed, and iOS won't replace it. Delete the old copy first; that clears its data. Or install a second copy."

    /// For when the copy on your phone has another App ID (InstallDiagnosis.otherAppID).
    static let otherAppIDDetail = "The copy on this iPhone was signed under a different App ID, and iOS won't replace it. Use the certificate and profile it was installed with, or delete the old copy first; that clears its data."

    /// Either manifest host answering is enough: the install picks whichever works.
    enum Reach: Sendable { case ok, offline, blocked }

    nonisolated static func manifestReachable() async -> Reach {
        // Both at once, or a blocked one makes you wait for the other.
        await withTaskGroup(of: Reach.self) { group in
            for host in [ManifestEndpoint.reachabilityProbe, ManifestEndpoint.fallback] {
                group.addTask { await reach(host) }
            }
            var offline = true
            for await answer in group {
                switch answer {
                case .ok:
                    group.cancelAll()
                    return .ok
                case .blocked: offline = false
                case .offline: break
                }
            }
            return offline ? .offline : .blocked
        }
    }

    nonisolated private static func reach(_ host: URL) async -> Reach {
        var request = URLRequest(url: host, timeoutInterval: 4)
        request.httpMethod = "HEAD"
        // Any answer at all means we can reach it. It's a plain file, so the Worker doesn't have to run.
        do {
            return try await URLSession.shared.data(for: request).1 is HTTPURLResponse ? .ok : .blocked
        } catch let error as URLError {
            let noNetwork: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
            return noNetwork.contains(error.code) ? .offline : .blocked
        } catch { return .blocked }
    }

    nonisolated static func freeSpace() -> Int64? {
        SignPipeline.freeSpace(URL(fileURLWithPath: NSHomeDirectory()))
    }

    // MARK: - Install

    /// Signs the app you're looking at before you tap. If it isn't done in time, or you change something, the tap does
    /// it.
    func signAhead(_ ipa: URL, options: SignOptions, certificateID: String?) async {
        guard BurrowSigner.enabled, current == nil, let cert = certificate(certificateID), options.certificateApp == nil,
              let profile = storedProfile(cert), let password = Keychain.get(account: cert.id) else { return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("install-ahead-\(UUID().uuidString)", isDirectory: true)
        let input = InstallRun.signInput(ipa: ipa, deleteAfterUnzip: false, work: work, cert: cert, paths: store.paths(cert.id),
                                         password: password, profile: profile, options: options, checkScheme: InstallRun.freeCheckScheme())
        await Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: work) }
            guard (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil else { return }
            BurrowDesk.shared.signAhead(input)
        }.value
    }

    func install(_ source: AppSource, title: String, options: SignOptions, certificateID: String?) -> AsyncStream<InstallStage> {
        start(source, title: title, options: options, cert: certificate(certificateID), selfUpdate: nil)
    }

    /// One Get with `cert`. `selfUpdate`: FastSign signing a newer FastSign over itself.
    private func start(_ source: AppSource, title: String, options: SignOptions, cert: Certificate?,
                       selfUpdate: SelfUpdate.Target?, refusal: SelfUpdate.Problem? = nil) -> AsyncStream<InstallStage> {
        current?.cancel()
        let (stream, continuation) = AsyncStream<InstallStage>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let run = InstallRun(cont: continuation)
        current = run
        lastRun = run
        run.describe(title: title, source: source, options: options, cert: cert, selfUpdate: selfUpdate != nil)
        lastReceipt = nil
        run.onSigning = { [weak self, weak run] news in if let run, self?.current === run { self?.onSigning?(news) } }
        run.onSigned = { [weak self] receipt in self?.lastReceipt = receipt }
        // This comes back once the prompt is open, but the install's still going. Show Apple's Prompt Again and Cancel
        // need it until the end.
        run.onFinished = { [weak self, weak run] in if let run, self?.current === run { self?.current = nil } }
        continuation.onTermination = { reason in
            if case .cancelled = reason { Task { @MainActor in run.cancel() } }
        }
        guard let cert else {
            run.finish(.failed(InstallFailure(title: "No certificate", reason: "There's no certificate to sign with.", action: "Add a certificate", log: "")))
            return stream
        }
        if let refusal {
            run.finish(.failed(InstallFailure(title: refusal.title, reason: refusal.reason, action: nil, log: "self-update: \(refusal)")))
            return stream
        }
        let paths = store.paths(cert.id)
        guard let password = Keychain.get(account: cert.id) else {
            run.finish(.failed(InstallFailure(title: "Certificate password missing",
                                              reason: "FastSign can't read this certificate's password from the Keychain. Remove the certificate and add it again.",
                                              action: nil, log: "keychain: no password item for \(cert.id)")))
            return stream
        }
        if case .local(let url) = source, url.path.hasPrefix(Self.importsDir.path) {
            importInUse = url.deletingLastPathComponent().lastPathComponent
        }
        run.task = Task {
            await run.perform(.init(source: source, title: title, options: options, cert: cert, paths: paths,
                                    password: password, selfUpdate: selfUpdate))
        }
        return stream
    }

    func cancel() {
        current?.cancel()
        current = nil
    }

    @ObservationIgnored var onSigning: ((SigningNews) -> Void)?
    var hashed: @Sendable () -> Double? { { BurrowDesk.shared.hashed } }

    func reopenPrompt() { current?.reopenPrompt() }

    /// Installs we gave up on that worked in the end. Now we know about that copy again.
    func lateLandings() -> [InstallAttempt] {
        let landed = AttemptLog.store.noteLateLandings { scheme in
            URL(string: "\(scheme)://").map(UIApplication.shared.canOpenURL) ?? false
        }
        for attempt in landed.reversed() {
            guard let scheme = attempt.checkScheme, let team = attempt.new.teamID, let appID = attempt.new.appID else { continue }
            InstallLedger.signed(attempt.bundleID, whole: !appID.hasSuffix("*"))
            InstallLedger.record(bundleID: attempt.bundleID, scheme: scheme, teamID: team, appID: appID,
                                 version: attempt.new.version, build: attempt.new.build,
                                 certificateID: attempt.new.certificateID, profileID: attempt.new.profileID)
        }
        return landed
    }

    /// The ledger's check scheme first (it answers on every iOS), then LaunchServices.
    func isInstalled(bundleID: String) -> Bool {
        if InstallLedger.answers(bundleID) == true { return true }
        return Workspace.isInstalled(bundleID)
    }

    func open(bundleID: String) -> Bool { Workspace.open(bundleID) }

    /// Work folders left behind by a crash or a kill.
    private static func cleanStaleWork() {
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        let prefixes = ["install-", "inspect-", "cert-import-"]
        // List them now, before there's anything new. Deleting can take a while with a few GB, so don't wait for it.
        let stale = items.filter { item in prefixes.contains { item.lastPathComponent.hasPrefix($0) } }
        guard !stale.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for item in stale { try? FileManager.default.removeItem(at: item) }
        }
    }

    func keepImports(_ folders: Set<String>) {
        let first = keptImports == nil
        keptImports = folders
        // At launch, only keep the imports Library needs. Wait for Library to load first, or we'd delete all of them.
        if first {
            let dir = Self.importsDir
            Task.detached(priority: .utility) { LibraryStorage.pruneImports(dir, keeping: folders) }
        }
    }
}

// MARK: - Self-update

extension LiveEngine: SelfUpdating {
    /// The certificate FastSign is signed with if you have it here, otherwise the active one. And what iOS would think
    /// of that.
    func selfUpdateReadiness() -> SelfUpdateReadiness {
        let target = SelfUpdateLive.target()
        let candidates = certificates.map {
            SelfUpdate.Candidate(id: $0.id, profileUUID: $0.profileUUID, usable: $0.expires > Date() && $0.revoked != true,
                                 fits: SelfUpdate.problems(target: target, profileTeam: $0.teamID,
                                                           profileAppID: $0.applicationIdentifier).isEmpty)
        }
        let pick = SelfUpdate.pickCertificate(candidates, signerIDs: SelfUpdateLive.signerIDs,
                                              ownProfileUUID: ProvisioningProfile.own?.uuid, activeID: activeCertificate?.id)
        let cert = pick.flatMap { pick in certificates.first { $0.id == pick.id } }
        var problems: [SelfUpdate.Problem] = []
        if let cert, let profile = storedProfile(cert) {
            problems = SelfUpdate.problems(target: target, profileTeam: profile.teamID, profileAppID: profile.applicationIdentifier)
        }
        return SelfUpdateReadiness(certificate: cert, reason: pick?.reason, problems: problems, target: target)
    }

    func installSelf(_ source: AppSource, sha256: String?, returningTo: SelfUpdate.Version?) -> AsyncStream<InstallStage> {
        var readiness = selfUpdateReadiness()
        readiness.target.returningTo = returningTo
        if case .local = source { readiness.target.anyVersion = true }
        var base = SignOptions()
        base.expectedSHA256 = sha256
        return start(source, title: "FastSign", options: SelfUpdate.signOptions(base, target: readiness.target),
                     cert: readiness.certificate, selfUpdate: readiness.target, refusal: readiness.problems.first)
    }
}

enum FSLog {
    static let engine = Logger(subsystem: "dev.fastsign", category: "engine")
}
