import Foundation
import Observation
import SwiftUI

/// Something that arrived from outside (Files, share sheet, a link).
enum Inbound: Identifiable {
    case certificate(files: [URL])
    var id: String {
        switch self {
        case .certificate(let files): "cert:" + files.map { $0.path() }.joined(separator: ",")
        }
    }
}

enum AppTab: Hashable {
    case browse, library, search
    /// A category in the iPad sidebar (regular width only). The phone never selects one.
    case category(String)
}

/// Everything the app knows. The engine comes from EngineFactory.make().
@MainActor
@Observable
final class AppModel {
    let engine: any SigningEngine
    let catalogue = CatalogueStore()
    /// Keeps `catalogue` current while FastSign is on screen (RootView starts and stops it).
    @ObservationIgnored private(set) lazy var keeper = CatalogueKeeper(catalogue: catalogue) { [weak self] in self?.isBusy == true }

    /// The tab you were on before Search.
    private(set) var lastNonSearchTab: AppTab = .browse
    var tab: AppTab = .browse {
        didSet {
            if tab != .search { lastNonSearchTab = tab }
        }
    }
    /// What's typed in Search. In here because on iOS 26 the field is part of the tab bar.
    var searchQuery = ""
    let recentSearches = RecentSearches()
    /// Where you are in Discover. In here so that an iPad can carry on there when the window gets smaller.
    var browsePath = NavigationPath()
    /// Library's navigation, kept here so Spotlight and imports can push onto it.
    var libraryPath = NavigationPath()
    /// A source link waiting for Add Source's confirmation.
    var sourceLink: SourceLinkRequest?
    /// Each iPad sidebar category's own stack of app pages, by slug.
    var categoryPaths: [String: [AppRoute]] = [:]
    private(set) var certificates: [Certificate] = []
    private(set) var activeCertificate: Certificate?
    private(set) var library: [InstalledApp] = [] { didSet { indexLibrary(); spotlightLibrary() } }
    /// Finds a record without going through all of them. Lower-case bundle ID to the first one that isn't a copy.
    private(set) var recordByBundleID: [String: InstalledApp] = [:]
    private(set) var prefs: Preferences

    /// The Get in flight (one at a time: the engine has a single cancel()).
    private(set) var session: InstallSession?
    var showInstallSheet = false
    /// App pages that are open. Those already show the install, so the bar can stay away.
    var openAppPages: Set<UUID> = []
    var showsInstallBar: Bool { session != nil && !showInstallSheet && openAppPages.isEmpty }
    var inbound: Inbound?
    var showCertificateSheet = false
    var showSettings = false
    /// What to do once Settings has closed.
    @ObservationIgnored var afterSettings: (@MainActor () -> Void)?
    var showOnboarding = false
    /// The early access note, for people who don't see the welcome screen.
    var showEarlyAccess = false
    var certificateIDError: String?
    var importError: String?
    /// Set by links like fastsign://app?bundleID=...; Discover pushes the app page.
    var pendingAppBundleID: String?
    /// IPAs opened from files, by AppRoute.local.
    var imports: [String: ImportState] = [:]
    /// An import that opened while you're in Search. SearchView takes it from here.
    var pendingSearchRoute: AppRoute?
    var installedBundles: Set<String> = []
    /// Reinstall all in progress or just finished (ReinstallAll.swift).
    var reinstallRun: ReinstallRun?
    /// FastSign has a new certificate since last time, and some apps are still on the old one.
    var selfResigned = false
    /// Certificates whose "move your apps over" offer was turned down with Not now.
    var reinstallDismissed = Set(UserDefaults.standard.stringArray(forKey: AppModel.reinstallDismissedKey) ?? [])

    /// Bumped to drive .sensoryFeedback.
    private(set) var getTaps = 0
    private(set) var successes = 0
    private(set) var warnings = 0

    func warn() { warnings += 1 }

    @ObservationIgnored private var installTask: Task<Void, Never>?

    /// Back to the tab you came from. Keeps what you typed.
    func leaveSearch() {
        tab = lastNonSearchTab
    }

    /// The category tabs only exist in the sidebar, so go to Discover if that's gone.
    func clearSidebarCategoryReturn() {
        if case .category = lastNonSearchTab { lastNonSearchTab = .browse }
    }

    /// FastSign got closed in the middle of an install. Say so once, instead of acting like nothing happened.
    var interruptedNotice: String?
    @ObservationIgnored private static let inFlightKey = "install.inFlight"

    /// The one-time offer of Faster signing, while it's up (FasterSigningOffer).
    var fasterSigningOffer: (title: String, message: String)?
    /// What "FastSign updated" would have said, kept for the offer to say along with its own.
    @ObservationIgnored var updatedLine: String?

    /// Updates for FastSign itself, and how the last one went.
    let selfUpdate = SelfUpdateModel()

    init(engine: any SigningEngine = EngineFactory.make()) {
        self.engine = engine
        prefs = Disk.load(Preferences.self, "preferences.json") ?? Preferences()
        #if DEBUG
        useLaunchLook()
        #endif
        AccentState.shared.accent = prefs.accent
        // Start on the page you picked in Settings. After that it stays wherever you go.
        UserDefaults.standard.set(prefs.startPage.rawValue, forKey: DiscoverSide.storageKey)
        library = Disk.loadList(InstalledApp.self, "library.json") ?? []
        indexLibrary()
        engine.keepImports(keptImportFolders)
        deleteOldTweaks()
        LibrarySpotlight.index(library)
        refreshEngine()
        noteSelfSigner()
        BackgroundRefresh.run = { [weak self] in
            guard let self, !self.isBusy else { return true }
            let reached = await self.catalogue.revalidate()
            await self.catalogue.settled()
            return reached
        }
        // This copy came with certificates, so wait for those before asking for one. If none of them worked, show the
        // welcome screen. If a source can't be reached we try again next time.
        let bundled = BundledCertificates.pending()
        let welcome = certificates.isEmpty && !prefs.skippedCertificate
        showOnboarding = welcome && !bundled.contains(where: \.hasCertificate)
        if !bundled.isEmpty || UserDefaults.standard.data(forKey: Self.pendingReposKey) != nil {
            Task { await importBundled(bundled, welcome: welcome) }
        }
        Self.dropPersistedLaunchKeys(UserDefaults.standard)
        noteLastLaunch(welcome: welcome)
        // They tapped "ready to install", so show the install screen again.
        Notify.opened = { [weak self] in
            guard let self, self.session != nil else { return }
            self.showInstallSheet = true
        }
    }

    #if DEBUG
    /// For screenshots, only this once: -FSAccent pink, -FSStartPage sources, -FSAppearance dark.
    private func useLaunchLook() {
        if let raw = UserDefaults.standard.string(forKey: "FSAppearance"), let look = Preferences.Appearance(rawValue: raw) {
            prefs.appearance = look
        }
        if let raw = UserDefaults.standard.string(forKey: "FSAccent"), let accent = Preferences.Accent(rawValue: raw) {
            prefs.accent = accent
        }
        if let raw = UserDefaults.standard.string(forKey: "FSStartPage"), let page = DiscoverSide(rawValue: raw) {
            prefs.startPage = page
        }
    }
    #endif

    /// How the last install ended, and things we only ask once. One alert at most.
    private func noteLastLaunch(welcome: Bool) {
        let defaults = UserDefaults.standard
        #if DEBUG
        // `-FSForgetFasterSigning YES` acts like nobody's ever touched the setting.
        if defaults.bool(forKey: "FSForgetFasterSigning") { defaults.removeObject(forKey: BurrowSigner.defaultsKey) }
        let lens = defaults.string(forKey: "FSLens") != nil
        #else
        let lens = false
        #endif
        AttemptLog.store.closeInterrupted()
        // iOS finished an update after we closed. Library already knows, so there's nothing to say.
        let newest = AttemptLog.store.all().first?.id
        let landed = noteLateLandings().contains { attempt in
            attempt.id == newest && library.contains { $0.checkScheme == attempt.checkScheme }
        }
        // FastSign just updated itself, or tried to. Say how it went, and skip the notice below.
        let selfUpdated = selfUpdate.readPendingAtLaunch()
        if let title = defaults.string(forKey: Self.inFlightKey) {
            defaults.removeObject(forKey: Self.inFlightKey)
            if !lens, !selfUpdated, !landed {
                interruptedNotice = "FastSign closed before \(title.isEmpty ? "the app" : title) finished installing. Tap Get to start again."
            }
        }
        // Only the welcome screen this time. If an alert shows up at the same time, iOS breaks: you never see the
        // welcome screen, and no other sheet opens until you restart.
        if welcome {
            selfUpdate.notice = nil
            interruptedNotice = nil
            FasterSigningOffer().settle()
            return
        }
        if !hasSeenEarlyAccess, selfUpdate.notice?.succeeded == true {
            // The early access note follows; two things to dismiss in a row is one too many.
            selfUpdate.notice = nil
        }
        if FasterSigningOffer().due, selfUpdate.updated, let notice = selfUpdate.notice {
            // One alert says both, once FastSign is on screen (offerFasterSigning).
            updatedLine = notice.message
            selfUpdate.notice = nil
        }
    }

    /// These are only for one launch. If one ever gets saved, FastSign would open that page every single time. So
    /// delete saved ones.
    private static func dropPersistedLaunchKeys(_ defaults: UserDefaults) {
        guard let id = Bundle.main.bundleIdentifier, var saved = defaults.persistentDomain(forName: id) else { return }
        let stale = ["FSOpenURL", "FSLens", "FSLensApp", "FSLensNotify", "FSSteps", "FSInstallStyle", "FSSelfUpdate",
                     "FSSelfUpdateBeta", "FSSelfUpdateAuto", "FSSelfUpdateAllowSame", "FSSelfUpdateSHA256", "FSSelfUpdateHandOff",
                     "FSSelfUpdateSettle", "FSSelfUpdateExitDelay", "FSSelfUpdateByBrowser", "FSDescFixture",
                     "FSForgetFasterSigning", "FSSigning", "FSWave", "FSFrames", "FSNotFirst", "FSSize", "FSPrompt", "FSNoPicture", "FSStalls"].filter { saved[$0] != nil }
        guard !stale.isEmpty else { return }
        for key in stale { saved[key] = nil }
        defaults.setPersistentDomain(saved, forName: id)
        FSLog.engine.notice("removed saved launch keys: \(stale.joined(separator: ","), privacy: .public)")
    }

    // MARK: Engine mirrors

    func refreshEngine() {
        #if DEBUG
        if lensFixture { return }
        #endif
        certificates = engine.certificates
        activeCertificate = engine.activeCertificate
        adoptLegacyScheme()
        installedBundles = Set(library.filter(probeInstalled).map(\.installedBundleID))
    }

    /// Installs that worked after we stopped waiting. Fix Library, and fix the screen that still says it failed.
    @discardableResult
    func noteLateLandings() -> [InstallAttempt] {
        guard !isBusy else { return [] }
        let landed = engine.lateLandings()
        for attempt in landed.reversed() {
            if let updated = LateRecords.landed(attempt, waiting: waitingRecords(), library: library) {
                library = updated
                saveLibrary()
                installedBundles.insert(attempt.bundleID)
            }
            forgetLanding(attempt.bundleID)
            if let run = reinstallRun {
                for i in run.items.indices where run.items[i].state == .failed
                    && run.items[i].app.installedBundleID.caseInsensitiveCompare(attempt.bundleID) == .orderedSame {
                    run.items[i].state = .done
                }
            }
            if let session, session.failure != nil, engine.lastAttempt?.id == attempt.id {
                session.receive(.done(seconds: Date().timeIntervalSince(session.startedAt), notes: engine.lastReceipt?.notes ?? []))
                successes += 1
                updatePrefs { $0.hasInstalledOnce = true }
            }
        }
        return landed
    }

    private func waitingRecords() -> [InstalledApp] {
        LateRecords.current(Disk.loadList(InstalledApp.self, LateRecords.file) ?? [])
    }

    private func forgetLanding(_ bundleID: String) {
        let waiting = waitingRecords()
        guard !waiting.isEmpty else { return }
        Disk.save(LateRecords.removing(bundleID, from: waiting), LateRecords.file)
    }

    @ObservationIgnored private var landingWatch: Task<Void, Never>?

    /// iOS sometimes finishes after we've given up. Keep asking for half an hour while FastSign's open, and again
    /// whenever you come back.
    private func watchForLateLanding() {
        landingWatch?.cancel()
        landingWatch = Task { [weak self] in
            for _ in 0..<360 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                if !self.noteLateLandings().isEmpty { return }
            }
        }
    }

    /// Is it on the phone right now? If it answers our scheme, yes. Older records don't have a scheme, so ask the
    /// engine, which isn't always right.
    private func probeInstalled(_ app: InstalledApp) -> Bool {
        if let scheme = app.checkScheme { return CheckScheme.answers(scheme) }
        return engine.isInstalled(bundleID: app.installedBundleID)
    }

    /// An old record without a scheme, and one scheme that answers but isn't on any record. Only we use those, so they
    /// probably belong together. Goes to the newest record. If that's wrong it sorts itself out later.
    private func adoptLegacyScheme() {
        let unseen = library.indices.filter {
            library[$0].checkScheme == nil && !engine.isInstalled(bundleID: library[$0].installedBundleID)
        }
        guard let newest = unseen.max(by: { library[$0].installedAt < library[$1].installedAt }) else { return }
        let held = Set(library.compactMap(\.checkScheme))
        let free = SelfUpdate.checkSchemes.filter { !held.contains($0) && CheckScheme.answers($0) }
        guard free.count == 1 else { return }
        library[newest].checkScheme = free[0]
        saveLibrary()
    }

    /// The Imports/<folder> each record's kept IPA lives in (ImportedIPA.relativePath).
    private var keptImportFolders: Set<String> {
        Set((library + waitingRecords()).compactMap { $0.importedIPA?.split(separator: "/").first.map(String.init) })
    }

    /// Always save it with this. The engine has to know which imports are still needed, or it deletes them.
    private func saveLibrary() {
        #if DEBUG
        if lensFixture { return }
        #endif
        engine.keepImports(keptImportFolders)
        Disk.save(library, "library.json")
    }

    /// Adds a certificate. The engine saves it right away, but Library shows the old one until you tap Done, so you can
    /// watch the new one land on top.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult {
        await engine.importCertificate(request)
    }

    /// The new certificate, on its way from the sheet to Library. `from` is where it starts.
    struct Landing: Equatable {
        var id: String
        var from: CGRect?
        var stamp = UUID()
    }
    private(set) var landing: Landing?
    /// Add Certificate is open, so new files go in there.
    var certificateImportOpen = false
    var incomingCertificateFiles: [URL] = []
    /// Certificate links from Safari or Messages.
    var incomingCertificateLinks: [URL] = []

    /// A certificate link got tapped. Opens Add Certificate and does the same as Paste It. The files are in the link.
    /// The welcome screen has its own way of doing this.
    func openCertificateLink(_ url: URL) {
        if !certificateImportOpen { incomingCertificateLinks = [] }
        incomingCertificateLinks.append(url)
        if !certificateImportOpen && !showOnboarding { inbound = .certificate(files: []) }
    }

    /// Certificate files from another app. If Add Certificate is open it takes them, otherwise it opens. Not on top of
    /// the welcome screen, iOS doesn't allow that.
    func openCertificateFiles(_ urls: [URL]) {
        if certificateImportOpen || showOnboarding {
            incomingCertificateFiles.append(contentsOf: urls)
        } else {
            inbound = .certificate(files: urls)
        }
    }

    /// Done on Add Certificate: the new pass becomes active and sits on top of the stack.
    func land(_ cert: Certificate, from frame: CGRect?) {
        engine.setActive(cert)
        refreshEngine()
        landing = Landing(id: cert.id, from: frame)
    }

    func setActive(_ certificate: Certificate) {
        #if DEBUG
        if lensFixture { activeCertificate = certificate; return }
        #endif
        engine.setActive(certificate)
        refreshEngine()
    }

    func remove(_ certificate: Certificate) {
        #if DEBUG
        if lensFixture {
            certificates.removeAll { $0.id == certificate.id }
            if activeCertificate?.id == certificate.id { activeCertificate = certificates.first }
            return
        }
        #endif
        engine.remove(certificate)
        refreshEngine()
    }

    /// Asks Apple about one certificate (the active one by default).
    func checkRevocation(_ certificate: Certificate? = nil) async {
        guard let certificate = certificate ?? activeCertificate else { return }
        #if DEBUG
        if lensFixture { return }   // a lens's certificates are fake; Apple never hears about them
        #endif
        _ = await engine.checkRevocation(certificate)
        refreshEngine()
    }

    // MARK: Preferences

    func updatePrefs(_ change: (inout Preferences) -> Void) {
        change(&prefs)
        if AccentState.shared.accent != prefs.accent { AccentState.shared.accent = prefs.accent }
        #if DEBUG
        if lensFixture { return }
        #endif
        Disk.save(prefs, "preferences.json")
    }

    func skipCertificate() {
        updatePrefs { $0.skippedCertificate = true }
        showOnboarding = false
    }

    func rememberedOptions(for bundleID: String) -> SignOptions {
        var options = prefs.options[bundleID.lowercased()] ?? SignOptions()
        options.expectedSHA256 = nil      // belongs to one build, never remembered
        // The certificate's own ID was only for that one install. Don't use it for a normal Get.
        if options.certificateApp != nil {
            options.certificateApp = nil
            options.bundleID = nil
            options.secondCopy = false
            options.notifications = true
        }
        return options
    }

    // MARK: Library

    private func indexLibrary() {
        recordByBundleID = InstalledApp.index(library)
        catalogue.installedApps = { [weak self] in self?.library ?? [] }
        catalogue.lookInside()
    }

    /// Spotlight follows the saved library only: a lens's fake apps never reach it.
    private func spotlightLibrary() {
        #if DEBUG
        if lensFixture { return }
        #endif
        LibrarySpotlight.index(library)
    }

    func record(for bundleID: String) -> InstalledApp? {
        recordByBundleID[bundleID.lowercased()]
    }

    /// From the last time we checked, so it's fast enough for every row.
    func isInstalled(_ bundleID: String) -> Bool {
        guard let app = record(for: bundleID) else { return false }
        return installedBundles.contains(app.installedBundleID)
    }

    func isInstalled(record app: InstalledApp) -> Bool { installedBundles.contains(app.installedBundleID) }

    /// A newer build of this app from any source. Same rule as Get.
    func update(for app: InstalledApp) -> CatalogueBuild? {
        catalogue.group(for: app)?.update(from: app.version, variant: app.variant, tweak: app.tweak)
    }

    /// "Keeps your data" only when it truly does: same team and App ID as the copy on the phone.
    func updateKeepsData(_ app: InstalledApp, ledger: [String: InstallLedger.Entry]? = nil) -> Bool {
        guard let team = app.teamID, let signer = certificate(for: app), team == signer.teamID else { return false }
        return !InstallLedger.changesAppID(app.installedBundleID, to: signer, known: ledger)
    }

    /// What Library knows when the engine can't see the app. If the copy on your phone is from another team, iOS won't
    /// replace it. You have to delete it, and its data goes too. So say that before downloading.
    func withLibraryChecks(_ checks: [PreflightCheck], bundleID: String, certificate: Certificate?) -> [PreflightCheck] {
        #if DEBUG
        if let lens = installWarnLens { return lens }
        #endif
        guard !checks.contains(where: { $0.id == "app.installed" }),
              let app = record(for: bundleID), let team = app.teamID, !team.isEmpty,
              let signing = certificate?.teamID, team != signing else { return checks }
        var out = checks
        out.append(PreflightCheck(id: "app.installed", label: "Installed", value: app.version, level: .warning,
                                  detail: "FastSign installed this app with another developer's certificate, and iOS won't replace that copy. If it's still here, delete the old copy first; that clears its data."))
        return out
    }

    func removeRecord(_ app: InstalledApp) {
        library.removeAll { $0.id == app.id }
        saveLibrary()
    }

    func open(_ app: InstalledApp) {
        #if DEBUG
        if lensFixture { return }
        #endif
        _ = engine.open(bundleID: app.installedBundleID)
    }

    func open(_ bundleID: String) {
        #if DEBUG
        if lensFixture { return }
        #endif
        let installed = record(for: bundleID)?.installedBundleID ?? bundleID
        _ = engine.open(bundleID: installed)
    }

    // MARK: Get

    func session(for bundleID: String) -> InstallSession? {
        guard let session, session.request.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame else { return nil }
        return session
    }

    var isBusy: Bool { session?.isRunning == true }

    func request(for build: CatalogueBuild, options: SignOptions? = nil) -> InstallRequest {
        if build.downloadURL.isFileURL { return importedRequest(build, options: options) }
        let build = catalogue.enriched(build)
        var options = options ?? rememberedOptions(for: build.bundleID)
        // The hash from our store, if there is one. The download has to match.
        options.expectedSHA256 = build.facts?.sha256.flatMap(Self.sha256Hex)
        let name = catalogue.displayName(for: build.groupKey, fallback: NameCleaner.base(build.rawName))
        return InstallRequest(source: .remote(build.downloadURL),
                              title: options.displayName ?? name,
                              subtitle: catalogue.variant(of: build),
                              bundleID: build.bundleID, version: build.version, sizeBytes: build.size,
                              iconURL: catalogue.iconURL(for: build), iconPNG: nil, sourceName: build.sourceName,
                              downloadURL: build.downloadURL,
                              options: options, app: build.groupKey)
    }

    /// 64 hex characters. Ignore anything else, or every install would fail.
    private static func sha256Hex(_ text: String) -> String? {
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    }

    func get(_ build: CatalogueBuild) {
        start(request(for: build))
    }

    func start(_ request: InstallRequest) {
        #if DEBUG
        if lensFixture || catalogue.sourcesFixture { return }   // a lens never installs anything
        #endif
        if let session, session.isRunning {
            showInstallSheet = true      // one at a time: show the one in flight
            return
        }
        guard activeCertificate != nil else {
            showCertificateSheet = true
            return
        }
        var request = request
        let signer = certificate(for: request.options)
        if request.options.certificateApp != nil {
            guard let replacing = checkCertificateID(request, signer: signer) else { return }
            request.options.replacingCertificateApp = replacing
        }
        getTaps += 1
        landingWatch?.cancel()
        let current = InstallSession(request: request, isFirstInstall: !prefs.hasInstalledOnce)
        current.signer = signer     // a switch mid-install mustn't change whose app it is
        session = current
        showInstallSheet = true
        engine.onSigning = { [weak current] in current?.hear($0) }
        current.hashed = engine.hashed
        let stages = stages(of: request, signer: signer)
        current.report = { [engine] in engine.lastAttempt.map(AttemptLog.report) }
        installTask = Task { [weak self] in
            defer { UserDefaults.standard.removeObject(forKey: AppModel.inFlightKey) }
            await self?.follow(current, stages)
        }
    }

    /// Can the app still use the certificate's own ID, and does that replace something? nil is a no, and they've been
    /// told.
    private func checkCertificateID(_ request: InstallRequest, signer: Certificate?) -> Bool? {
        guard let app = request.options.certificateApp, let cert = signer, let id = request.options.bundleID,
              id == CertificateIDPolicy.target(cert.applicationIdentifier, team: cert.teamID),
              (catalogue.group(for: request.bundleID)?.id ?? request.bundleID).lowercased() == app.lowercased()
        else {
            certificateIDError = "The signing profile or app changed. Choose the certificate ID again."
            return nil
        }
        let status = certificateStatus(id: id, app: app, team: cert.teamID)
        guard !status.blocked else {
            certificateIDError = "This bundle ID is already in use. Turn off Use certificate ID to install alongside the other app."
            return nil
        }
        // Library has it on record, even if we can't see it. If it is there, that's the one to replace.
        return status == .existing || certificateRecord(id).map { recordMatchesApp($0, app: app) } == true
    }

    /// Hands the install to the engine, and remembers the choices made for it.
    private func stages(of request: InstallRequest, signer: Certificate?) -> AsyncStream<InstallStage> {
        if request.isSelfUpdate, let updater = engine as? SelfUpdating {
            // This is FastSign itself. It closes at the end, so there's nothing to remember here.
            return updater.installSelf(request.source, sha256: request.options.expectedSHA256, returningTo: request.returningTo)
        }
        if request.options.certificateApp != nil {
            // The certificate's own ID is only for this install. Save what they picked under the app's normal ID.
            var saved = rememberedOptions(for: request.bundleID)
            saved.certificateApp = nil
            saveCustomisation(saved, for: request.bundleID)
        } else {
            // Saved under the ID it's installed as, so a copy doesn't change the original.
            saveCustomisation(request.options, for: request.options.bundleID ?? request.bundleID)
        }
        UserDefaults.standard.set(request.options.displayName ?? request.title, forKey: Self.inFlightKey)
        return engine.install(request.source, title: request.title, options: request.options, certificateID: signer?.id)
    }

    private func follow(_ current: InstallSession, _ stages: AsyncStream<InstallStage>) async {
        var handedOver = false
        for await stage in stages {
            // Library first, because every page checks it as soon as the install stops.
            if case .done = stage { finished(current) }
            current.receive(stage)
            switch stage {
            case .installing, .waitingForIOS, .waitingForClose:
                guard !handedOver, !current.request.isSelfUpdate else { break }
                handedOver = true
                Disk.save(LateRecords.adding(record(of: current), to: waitingRecords()), LateRecords.file)
                engine.keepImports(keptImportFolders)
            case .failed(let failure) where failure.isCancellation:
                closeCancelled(current)
            case .failed:
                warn()
                if handedOver { watchForLateLanding() }
            default: break
            }
        }
        guard current.isRunning else { return }
        // The stream ended without a final stage: say so plainly rather than spin forever.
        withAnimation(Theme.smooth) {
            current.apply(.failed(InstallFailure(title: "Install stopped", reason: "FastSign lost track of the install.",
                                                 action: "Try Again", log: "stream ended early")))
        }
        warn()
    }

    func retry() {
        guard let ended = session else { return }
        session = nil
        start(ended.request)
    }

    func cancel() {
        UserDefaults.standard.removeObject(forKey: Self.inFlightKey)
        engine.cancel()
        installTask?.cancel()
        if let session, session.isRunning {
            session.apply(.failed(InstallFailure(title: "Cancelled", reason: "Nothing was installed.", action: nil,
                                                 log: "cancelled by user", isCancellation: true)))
            closeCancelled(session)
        } else {
            showInstallSheet = false
        }
    }

    /// They meant to cancel, so close it and don't leave anything behind. If the screen's open, wait until it's gone,
    /// or it goes blank halfway.
    private func closeCancelled(_ cancelled: InstallSession) {
        guard session === cancelled else { return }
        if showInstallSheet { showInstallSheet = false } else { session = nil }
    }

    /// The install screen closed. If they've seen how it ended, forget about it. The bar is only for installs that are
    /// running or that they haven't seen yet.
    func endedSessionClosed() {
        if let session, !session.isRunning { self.session = nil }
    }

    func dismissSession() {
        showInstallSheet = false
        endedSessionClosed()
    }

    #if DEBUG
    @ObservationIgnored var lensStarted = false
    /// Set by `-FSLens library-*`. Everything's fake, nothing gets saved or installed.
    @ObservationIgnored private(set) var lensFixture = false

    /// `-FSLens customise*` opens the editor once.
    var customiseLens: String?

    /// `-FSLens cert-*`: the Add Certificate sheet's flow, handed over when the sheet appears.
    var importLens: CertImportFlow?

    /// A lens certificate landing: in memory only, the engine never sees it.
    func landLens(_ cert: Certificate, from frame: CGRect?) {
        certificates.removeAll { $0.id == cert.id }
        certificates.append(cert)
        activeCertificate = cert
        landing = Landing(id: cert.id, from: frame)
    }

    func applyLibraryFixture(certificates: [Certificate], active: Certificate?, library: [InstalledApp]) {
        lensFixture = true
        self.certificates = certificates
        activeCertificate = active
        self.library = library
    }
    /// The running background lens (`-FSLens bg-*`), shown as a panel over Discover.
    var backgroundLens: BackgroundLens?
    /// `-FSLens install-warn-team` shows these checks instead of the real ones.
    @ObservationIgnored var installWarnLens: [PreflightCheck]?

    /// Lenses put their frozen install screen up here (`session` stays private(set)).
    func showLensSession(_ lensSession: InstallSession) {
        session = lensSession
        showInstallSheet = true
    }
    #endif

    private func finished(_ done: InstallSession) {
        successes += 1
        updatePrefs { $0.hasInstalledOnce = true }
        guard !done.request.isSelfUpdate else { return }
        let record = record(of: done)
        let installedID = record.installedBundleID
        // On a copy: every change to `library` makes the index and Spotlight start over.
        var updated = library
        updated.removeAll { $0.installedBundleID.caseInsensitiveCompare(installedID) == .orderedSame }
        // Nobody had this scheme when we started. So if another record has it, that app's been deleted.
        if let scheme = record.checkScheme {
            for i in updated.indices where updated[i].checkScheme == scheme { updated[i].checkScheme = nil }
        }
        updated.insert(record, at: 0)
        library = updated
        saveLibrary()
        forgetLanding(installedID)
        installedBundles.insert(installedID)
    }

    /// Library's record of what this install puts on the phone.
    private func record(of done: InstallSession) -> InstalledApp {
        let request = done.request
        // The engine's receipt says what really landed; the request's IDs are what was asked for.
        let receipt = engine.lastReceipt
        let installedID = receipt?.bundleID ?? request.options.bundleID ?? request.bundleID
        let signer = done.signer ?? activeCertificate
        let whose = InstalledApp.identity(bundleID: request.bundleID, app: request.app, options: request.options,
                                          installedID: installedID, groupFor: { catalogue.group(for: $0) })
        var signed = request.options
        signed.replacingCertificateApp = false
        signed.expectedSHA256 = nil
        let icon = Self.icon(for: request)
        var record = InstalledApp(installedBundleID: installedID, originalBundleID: whose.original,
                                  canonicalBundleID: whose.canonical,
                                  name: request.options.displayName ?? request.title,
                                  variant: request.subtitle, version: request.version,
                                  sizeBytes: request.sizeBytes ?? done.downloadTotal,
                                  iconURL: icon.url, iconPNG: icon.data,
                                  sourceName: request.sourceName, downloadURL: request.downloadURL,
                                  teamID: signer?.teamID, secondCopy: whose.isCopy, installedAt: .now,
                                  certificateID: signer?.id, signerName: signer.map(Pass.holder),
                                  signerExpires: signer?.expires, options: signed)
        record.checkScheme = receipt?.checkScheme
        // The catalogue's word first: later builds are compared with what it says of them.
        let facts = catalogue.group(for: whose.canonical)?.builds
            .first { $0.downloadURL == request.downloadURL && $0.facts != nil }?.facts
        record.inside = facts?.inside ?? receipt?.inside
        record.insideIDs = facts?.tweakIds
        if case .local(let url) = request.source { record.importedIPA = ImportedIPA.relativePath(url) }
        return record
    }
}
