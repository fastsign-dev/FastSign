import Foundation
import Observation
import UIKit

/// Update FastSign in Settings, the beta switch, and what to say after an update. If there's nowhere to look for
/// updates, the row isn't there.
@MainActor
@Observable
final class SelfUpdateModel {
    enum State: Equatable {
        case unconfigured                     // no source: no row
        case checking
        case upToDate(SelfUpdate.Version)     // the source's build isn't newer
        case available(SelfUpdate.Offer)
        case returnToStable(SelfUpdate.Offer) // Beta updates is off, a beta is running, and this is Stable
        case unavailable(String)              // the source couldn't be read: one plain line
    }

    private(set) var state: State = .unconfigured
    /// Why this certificate can't update FastSign, shown as an alert from the row.
    var blocked: SelfUpdate.Problem?
    /// This iOS can't update FastSign from inside: the row's alert with the website instead.
    var byBrowser = false
    /// What to say after FastSign has updated itself, once.
    var notice: (title: String, message: String, showLog: Bool, succeeded: Bool)?
    /// The last self-update's log (kept after the alert closes, for Copy Log).
    @ObservationIgnored private(set) var lastLog = ""
    /// Goes up with every check, so an older one that answers late gets ignored.
    @ObservationIgnored private var checkID = 0
    @ObservationIgnored private var launchChecking = false
    /// "FastSign 1.3 is available."
    var prompt: SelfUpdate.Offer?

    /// Betas. If you've never touched the switch, it's on if you're running one. Always off if you update from the
    /// website, there's only Stable there.
    var wantsBeta: Bool { SelfUpdateLive.updatesItself && betaSetting }
    private var betaSetting = UserDefaults.standard.object(forKey: SelfUpdateModel.betaKey) as? Bool
        ?? SelfUpdateLive.runningVersion.isBeta

    private static let betaKey = "selfUpdate.beta"
    private static let snoozeKey = "selfUpdate.snooze"
    private static let skippedKey = "selfUpdate.skipped"

    /// Saves it and looks again. If you'd said Later, that was about the other kind.
    func setBeta(_ on: Bool) {
        betaSetting = on
        prompt = nil
        UserDefaults.standard.set(on, forKey: Self.betaKey)
        UserDefaults.standard.removeObject(forKey: Self.snoozeKey)
        Task { await refresh() }
    }

    private var savedSnooze: SelfUpdate.Snooze? {
        UserDefaults.standard.data(forKey: Self.snoozeKey).flatMap { try? JSONDecoder().decode(SelfUpdate.Snooze.self, from: $0) }
    }

    /// Looks for an update when you open or come back to FastSign. `clear` gets asked again after the answer's in,
    /// because you might have opened something by then.
    func launchCheck(clear: () -> Bool) async {
        guard SelfUpdateLive.configuredSource != nil, !launchChecking, prompt == nil, clear() else { return }
        // Everything is quiet for now: don't even ask the server.
        if let snooze = savedSnooze, snooze.only == nil, snooze.covers(nil, running: running, at: Date()) { return }
        launchChecking = true
        defer { launchChecking = false }
        await refresh()
        guard case .available(let offer) = state, clear(),
              SelfUpdate.shouldPrompt(offer, running: running, skipped: UserDefaults.standard.string(forKey: Self.skippedKey),
                                      snooze: savedSnooze, now: Date())
        else { return }
        prompt = offer
    }

    /// Later: no alert for a day, unless FastSign is updated before then.
    func later() {
        snooze(only: nil)
        prompt = nil
    }

    /// If you cancel this one, we don't ask again for a day. Unless there's an even newer one.
    func accept(_ offer: SelfUpdate.Offer) {
        snooze(only: offer.version)
        prompt = nil
    }

    private func snooze(only version: SelfUpdate.Version?) {
        let snooze = SelfUpdate.Snooze(at: Date(), running: running, only: version)
        if let data = try? JSONEncoder().encode(snooze) { UserDefaults.standard.set(data, forKey: Self.snoozeKey) }
    }

    func skip(_ offer: SelfUpdate.Offer) {
        if let version = offer.version { UserDefaults.standard.set(version.description, forKey: Self.skippedKey) }
        prompt = nil
    }

    var running: SelfUpdate.Version { SelfUpdateLive.runningVersion }

    /// Reads what the last update left behind. true if there was one, so nobody else has to say that FastSign got
    /// closed.
    func readPendingAtLaunch() -> Bool {
        let store = SelfUpdateLive.store
        guard let pending = store.load() else { return false }
        store.clear()
        let outcome = SelfUpdate.outcome(pending, running: running, bundleID: Bundle.main.bundleIdentifier ?? "",
                                         copyID: SelfUpdateLive.copyID, now: Date())
        FSLog.engine.notice("self-update record: \(String(describing: outcome), privacy: .public) stage \(pending.stage.rawValue, privacy: .public)")
        if let said = SelfUpdate.notice(outcome) {
            let head = "FastSign self-update \(pending.from) to \(pending.to), last stage \(pending.stage.rawValue), now \(running)"
            lastLog = ([head] + pending.log).joined(separator: "\n")
            var showLog = false
            if case .notApplied = outcome { showLog = true }
            #if DEBUG
            showLog = true
            #endif
            var succeeded = true
            if case .notApplied = outcome { succeeded = false }
            notice = (said.title, said.message, showLog, succeeded)
        }
        return true
    }

    /// Asks both feeds. If the beta one's broken, act like it isn't there.
    func refresh() async {
        guard let source = SelfUpdateLive.configuredSource else { state = .unconfigured; return }
        checkID += 1
        let id = checkID, wantsBeta = wantsBeta
        state = .checking
        async let betaOffer = Self.betaOffer(wantsBeta)
        let result: State
        do {
            let stable = try await SelfUpdateLive.offer(from: source)
            result = Self.state(SelfUpdate.choose(stable: stable, beta: await betaOffer, wantsBeta: wantsBeta,
                                                  running: running, allowSame: allowSame))
        } catch {
            if case .update(let offer) = SelfUpdate.choose(stable: nil, beta: await betaOffer, wantsBeta: wantsBeta, running: running) {
                result = .available(offer)
            } else {
                result = .unavailable(Self.reason(error))
            }
        }
        if id == checkID { state = result }
    }

    private static func betaOffer(_ wanted: Bool) async -> SelfUpdate.Offer? {
        guard wanted, let source = SelfUpdateLive.betaSource else { return nil }
        return try? await SelfUpdateLive.offer(from: source)
    }

    private static func state(_ choice: SelfUpdate.Choice?) -> State {
        switch choice {
        case .update(let offer): .available(offer)
        case .returnToStable(let offer): .returnToStable(offer)
        case .upToDate(let version): .upToDate(version)
        case nil: .unavailable("The update information couldn't be read.")
        }
    }

    private static func reason(_ error: Error) -> String {
        switch error as? SelfUpdateLive.LookupError {
        case .missingFile: "The update file isn't there."
        case .notAnApp: "The update file isn't an app."
        case .badFeed: "The update information couldn't be read."
        default: "Couldn't check for an update. Check your connection."
        }
    }

    private var allowSame: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "FSSelfUpdateAllowSame")
        #else
        return false
        #endif
    }

    /// The row's second line.
    var line: String {
        switch state {
        case .unconfigured: return ""
        case .checking: return "Checking"
        case .upToDate: return "Up to date"
        case .available(let offer):
            if offer.version != nil { return "Available" }
            if case .remote(let url) = offer.location { return "Test build from \(url.host ?? "a link")" }
            return "Test build from a file"
        case .returnToStable: return "You're on \(running)"
        case .unavailable(let why): return why
        }
    }

    /// The version at the end of the row.
    var figure: String? {
        switch state {
        case .available(let offer), .returnToStable(let offer): return offer.version?.description
        case .upToDate: return running.description
        default: return nil
        }
    }
}

enum SelfUpdatePrep {
    case ready(InstallRequest)
    case blocked(SelfUpdate.Problem)
    case noCertificate
    case byBrowser
    case nothing
}

extension AppModel {
    /// They tapped the row. Either gives you the install, or says why not.
    func prepareSelfUpdate() -> SelfUpdatePrep {
        switch selfUpdate.state {
        case .available(let update): prepareSelfUpdate(update)
        case .returnToStable(let stable): prepareSelfUpdate(stable, returningTo: stable.version)
        default: .nothing
        }
    }

    private func prepareSelfUpdate(_ offer: SelfUpdate.Offer, returningTo: SelfUpdate.Version? = nil) -> SelfUpdatePrep {
        guard SelfUpdateLive.updatesItself else { return .byBrowser }
        guard let updater = engine as? SelfUpdating else { return .nothing }
        let ready = updater.selfUpdateReadiness()
        guard ready.certificate != nil else { return .noCertificate }
        if let problem = ready.problems.first { return .blocked(problem) }
        var options = SignOptions()
        options.expectedSHA256 = offer.sha256
        let source: AppSource = switch offer.location {
        case .remote(let url): .remote(url)
        case .file(let url): .local(url)
        }
        let request = InstallRequest(source: source, title: "FastSign",
                                     subtitle: offer.version.map { returningTo == nil ? "Update to \($0)" : "Return to Stable \($0)" } ?? "Update",
                                     bundleID: Bundle.main.bundleIdentifier ?? SelfUpdate.builtBundleID,
                                     version: offer.version?.short ?? "", sizeBytes: offer.sizeBytes,
                                     iconURL: nil, iconPNG: SelfUpdateLive.iconPNG, sourceName: nil, downloadURL: nil,
                                     options: options, isSelfUpdate: true, returningTo: returningTo)
        return .ready(request)
    }

    /// They opened a FastSign IPA. It goes over this one like an update, with everything still here.
    func isOwnFile(_ file: URL, bundleID: String) -> Bool {
        file.isFileURL && SelfUpdate.isOwn(bundleID, runningID: Bundle.main.bundleIdentifier ?? "",
                                           taken: record(for: bundleID) != nil)
    }

    /// `request` if it's for a FastSign they opened. A copy has an ID of its own, and is just another app.
    func startOwnFile(_ request: InstallRequest) -> Bool {
        guard !request.isSelfUpdate, case .local(let file) = request.source, request.options.bundleID == nil, !request.options.secondCopy,
              isOwnFile(file, bundleID: request.bundleID), let updater = engine as? SelfUpdating else { return false }
        guard SelfUpdateLive.updatesItself else {
            selfUpdate.notice = ("Update from the website", SelfUpdate.browserSteps(iOSMajor: SelfUpdateLive.iOSMajor), false, false)
            return true
        }
        let ready = updater.selfUpdateReadiness()
        var request = request
        request.options = SignOptions()
        request.isSelfUpdate = true
        startSelfUpdate(ready.certificate == nil ? .noCertificate : ready.problems.first.map { .blocked($0) } ?? .ready(request))
        return true
    }

    func launchSelfUpdateCheck() async {
        #if DEBUG
        guard UserDefaults.standard.string(forKey: "FSLens") == nil,
              !UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto") else { return }
        #endif
        await selfUpdate.launchCheck {
            !showOnboarding && !earlyAccessDue && !showEarlyAccess && dnsQuestion == nil && !showInstallSheet && session == nil
        }
    }

    /// Update from the alert. Installs what the alert said, even if there's been another check since.
    func startPromptedSelfUpdate(_ offer: SelfUpdate.Offer) {
        selfUpdate.accept(offer)
        startSelfUpdate(prepareSelfUpdate(offer))
    }

    /// Starts it, or says why it can't. `ifNothing` runs if there's nothing to install.
    private func startSelfUpdate(_ prep: SelfUpdatePrep, ifNothing: () -> Void = {}) {
        switch prep {
        case .ready(let request): start(request)
        case .blocked(let problem): selfUpdate.notice = (problem.title, problem.reason, false, false)
        case .noCertificate: showCertificateSheet = true
        case .byBrowser: UIApplication.shared.open(SelfUpdateLive.websiteURL)
        case .nothing: ifNothing()
        }
    }

    #if DEBUG
    /// `-FSSelfUpdate <link> -FSSelfUpdateAuto YES` updates right after opening, for testing.
    func autoStartSelfUpdate() async {
        guard UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto") else { return }
        showOnboarding = false
        try? await Task.sleep(for: .seconds(1.5))
        await selfUpdate.refresh()
        startSelfUpdate(prepareSelfUpdate()) { importError = "No FastSign update: \(selfUpdate.line)" }
    }
    #endif
}
