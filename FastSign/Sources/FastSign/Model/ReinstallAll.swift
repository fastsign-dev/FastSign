import CryptoKit
import Foundation
import Observation
import SwiftUI

// Reinstall all, for when a certificate gets revoked or runs out. Signs every app again with a good one, one after the
// other. You still have to tap Install for each, there's no way around that.

/// The certificate FastSign itself is signed with, from its own profile.
struct SelfSigner: Codable, Equatable, Sendable {
    /// SHA-256 of each developer certificate in the profile (the same hex as Certificate.id).
    var certificateIDs: [String]
    var teamID: String?
    var expires: Date?

    static let key = "self.signer"
    /// This launch's. nil on the simulator and in anything without a profile.
    static let mine = ProvisioningProfile.own.map(SelfSigner.init(profile:))

    init(profile: ProvisioningProfile) {
        certificateIDs = profile.developerCertificates.map { SHA256.hash(data: $0).hexString }
        teamID = profile.teamID
        expires = profile.expiration
    }

    /// Whether FastSign has a new certificate since last time. The first time doesn't count.
    static func changedSinceLastLaunch(defaults: UserDefaults = .standard) -> Bool {
        guard let now = mine else { return false }
        let before = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SelfSigner.self, from: $0) }
        if let data = try? JSONEncoder().encode(now) { defaults.set(data, forKey: key) }
        guard let before else { return false }
        return Set(before.certificateIDs).isDisjoint(with: now.certificateIDs)
    }
}

/// What Library offers: these apps, signed again with `target`.
struct ReinstallOffer: Equatable {
    enum Why: Equatable {
        /// Their certificate was revoked or has ended: they no longer open.
        case dead
        /// Their certificate ends within two weeks, and `target` lasts longer.
        case ending(Date)
        /// A newer certificate is active and outlasts theirs (dismissable: nothing is broken yet).
        case changed
    }
    struct Skip: Equatable, Identifiable {
        var app: InstalledApp
        var reason: String
        var id: String { app.id }
    }

    var target: Certificate
    var apps: [InstalledApp]
    var skipped: [Skip]
    var why: Why
    /// FastSign itself came back signed by another certificate (reinstalled from outside).
    var selfResigned: Bool
    /// The target isn't the active certificate yet: starting switches to it.
    var switches: Bool

    var holder: String { Pass.holder(target) }
    var dismissable: Bool { why == .changed && !selfResigned }

    /// "Reinstall 8 apps with Alex Morgan".
    var buttonTitle: String { "Reinstall \(Self.apps(apps.count)) with \(holder)" }

    static func apps(_ count: Int) -> String { count == 1 ? "1 app" : "\(count) apps" }

    /// The sentence above the button, in plain words.
    var explanation: String {
        let until = Pass.date(target.expires)
        let lead = selfResigned ? "FastSign was reinstalled with a new certificate. " : ""
        let these = apps.count == 1 ? "This app" : "These \(apps.count) apps"
        switch why {
        case .dead:
            return lead + "\(these) stopped opening because their certificate ended or was revoked. Reinstalling signs "
                + "them with \(holder), so they work until \(until)."
        case .ending(let end):
            return lead + "\(these) stop opening on \(Pass.shortDate(end)). Reinstall now to keep them working until \(until)."
        case .changed:
            return lead + "\(these) are signed with an older certificate. Reinstall to keep them working until \(until)."
        }
    }
}

extension AppModel {
    /// The certificate to move everything to. The active one if it's fine, then FastSign's own, then whichever lasts
    /// longest. nil if none of them work.
    func reinstallTarget() -> Certificate? {
        if let active = activeCertificate, PassStatus(active) == .fine { return active }
        let fine = certificates.filter { PassStatus($0) == .fine }
        if let mine = SelfSigner.mine, let own = fine.first(where: { mine.certificateIDs.contains($0.leafID) }) { return own }
        return fine.max { $0.expires < $1.expires }
    }

    /// Whether to offer it. Counts apps whose certificate is revoked, over, or done within two weeks. It takes two or
    /// more, because one app already has its own button. If FastSign itself has a new certificate, one's enough.
    func reinstallOffer(now: Date = .now) -> ReinstallOffer? {
        guard let target = reinstallTarget(), !library.isEmpty else { return nil }
        enum Bucket { case dead, ending(Date), older }
        var dead: [InstalledApp] = [], ending: [(InstalledApp, Date)] = [], older: [InstalledApp] = []
        var skipped: [ReinstallOffer.Skip] = []
        for app in library.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let signer = self.signer(for: app)
            guard signer.key != target.id else { continue }
            // You picked this certificate for the app and it still works, so leave it.
            if let picked = pickedCertificate(choices(for: app)), picked.id != target.id { continue }
            let bucket: Bucket?
            switch signer.state(now: now) {
            case .revoked, .ended: bucket = .dead
            case .ending(let end): bucket = target.expires > end ? .ending(end) : nil
            case .fine:
                // We don't know who signed it, or its certificate ends earlier. Worth doing if we're at it. Another
                // profile for the same certificate was on purpose, so leave those.
                bucket = Certificate.leafID(signer.key) == target.leafID ? nil : (signer.expires.map { $0 < target.expires } ?? true) ? .older : nil
            }
            guard let bucket else { continue }
            if let reason = reinstallBlocker(app, target: target) {
                skipped.append(.init(app: app, reason: reason))
                continue
            }
            switch bucket {
            case .dead: dead.append(app)
            case .ending(let end): ending.append((app, end))
            case .older: older.append(app)
            }
        }
        let why: ReinstallOffer.Why
        var apps: [InstalledApp]
        if !dead.isEmpty {
            why = .dead
            apps = dead + ending.map(\.0)
        } else if let soonest = ending.map(\.1).min() {
            why = .ending(soonest)
            apps = ending.map(\.0)
        } else {
            why = .changed
            apps = older
            if !selfResigned, reinstallDismissed.contains(target.id) { return nil }
        }
        // Broken ones first. The older ones come along if we're doing this anyway.
        if why != .changed { apps += older }
        guard apps.count >= (selfResigned ? 1 : 2) else { return nil }
        return ReinstallOffer(target: target, apps: apps, skipped: skipped, why: why, selfResigned: selfResigned,
                              switches: activeCertificate?.id != target.id)
    }

    /// Why an app can't simply be signed again with `target`, in words; nil when it can.
    func reinstallBlocker(_ app: InstalledApp, target: Certificate) -> String? {
        guard canReinstall(app) else {
            return app.downloadURL == nil && catalogue.group(for: app) == nil
                ? "Imported from a file FastSign no longer has." : "This version is no longer in your sources."
        }
        if app.options?.certificateApp != nil,
           CertificateIDPolicy.target(target.applicationIdentifier, team: target.teamID) != app.installedBundleID {
            return "This app uses a different profile’s bundle ID. Choose the matching profile."
        }
        // iOS won't install over a copy from another team; it has to go first, data and all.
        if app.teamID != target.teamID, isInstalled(record: app) {
            return app.teamID == nil
                ? "FastSign doesn't know who signed it. Delete it from your Home Screen first, then reinstall it here."
                : "Signed by another team. Delete it from your Home Screen first, then reinstall it here."
        }
        if isInstalled(record: app), InstallLedger.changesAppID(app.installedBundleID, to: target) {
            return "Signed with a different profile. Delete it from your Home Screen first, then reinstall it here."
        }
        return nil
    }

    /// They said not now, so don't ask again for this certificate.
    func dismissReinstallOffer(_ offer: ReinstallOffer) {
        guard offer.dismissable else { return }
        reinstallDismissed.insert(offer.target.id)
        #if DEBUG
        if lensFixture { return }
        #endif
        UserDefaults.standard.set(Array(reinstallDismissed), forKey: Self.reinstallDismissedKey)
    }

    static let reinstallDismissedKey = "reinstall.dismissed"

    // MARK: Running

    /// Signs them all again, one after the other. Switches to the new certificate first.
    func startReinstallAll(_ offer: ReinstallOffer) {
        guard reinstallRun?.isActive != true else { return }
        if offer.switches { setActive(offer.target) }
        reinstallRun = ReinstallRun(target: offer.target, apps: offer.apps)
        resumeReinstallAll()
    }

    /// Runs (or carries on with) whatever is still waiting.
    func resumeReinstallAll() {
        guard let run = reinstallRun else { return }
        run.paused = nil
        run.stopAfterCurrent = false
        run.requeueFailed()
        run.task?.cancel()
        run.task = Task { [weak self] in await self?.drive(run) }
    }

    private func drive(_ run: ReinstallRun) async {
        for i in run.items.indices where run.items[i].state == .waiting {
            if Task.isCancelled { return }
            if run.stopAfterCurrent { run.paused = .stopped; return }
            let app = run.items[i].app
            guard let request = reinstallRequest(for: app) else {
                run.items[i].state = .skipped
                continue
            }
            // Something else is still installing, so wait for that.
            while isBusy { try? await Task.sleep(for: .milliseconds(400)); if Task.isCancelled { return } }
            run.items[i].state = .running
            start(request)
            #if DEBUG
            if lensFixture { return }
            #endif
            guard let install = session, install.request.bundleID == request.bundleID else {
                run.items[i].state = .failed
                run.paused = .failed(app.name)
                return
            }
            while install.isRunning { try? await Task.sleep(for: .milliseconds(300)); if Task.isCancelled { return } }
            if install.isDone {
                run.items[i].state = .done
            } else if install.failure?.isCancellation == true {
                run.items[i].state = .waiting
                run.paused = .stopped
                return
            } else {
                run.items[i].state = .failed
                run.paused = .failed(app.name)
                return
            }
            // A beat on the finished install before the next one replaces it.
            try? await Task.sleep(for: .milliseconds(1200))
        }
        run.finished = true
        if run.items.allSatisfy({ $0.state == .done }) { selfResigned = false }
    }

    func stopReinstallAllAfterCurrent() { reinstallRun?.stopAfterCurrent = true }

    func closeReinstallRun() {
        reinstallRun?.task?.cancel()
        reinstallRun = nil
    }

    // MARK: FastSign re-signed

    /// FastSign has a different certificate than last time, usually because the old one got revoked. Check all of them
    /// with Apple, so you see right away what's broken.
    func noteSelfSigner() {
        #if DEBUG
        if lensFixture { return }
        #endif
        guard SelfSigner.changedSinceLastLaunch() else { return }
        selfResigned = true
        Task { for certificate in certificates { await checkRevocation(certificate) } }
    }
}

/// One Reinstall all, in progress or finished.
@MainActor
@Observable
final class ReinstallRun {
    enum State: Equatable { case waiting, running, done, failed, skipped }
    enum Pause: Equatable {
        /// Stopped by you: Stop after this one, or Cancel on the install screen.
        case stopped
        /// An install failed; the rest wait.
        case failed(String)
    }
    struct Item: Identifiable, Equatable {
        var app: InstalledApp
        var state: State = .waiting
        var id: String { app.id }
    }

    let target: Certificate
    var items: [Item]
    var paused: Pause?
    var stopAfterCurrent = false
    var finished = false
    @ObservationIgnored var task: Task<Void, Never>?

    init(target: Certificate, apps: [InstalledApp]) {
        self.target = target
        items = apps.map { Item(app: $0) }
    }

    /// Failed apps get another go, but after the ones still waiting. Otherwise one that never works blocks the rest.
    func requeueFailed() {
        let failed = items.filter { $0.state == .failed }.map { Item(app: $0.app) }
        items = items.filter { $0.state != .failed } + failed
    }

    var total: Int { items.count }
    var doneCount: Int { items.filter { $0.state == .done }.count }
    var remaining: Int { items.filter { $0.state == .waiting || $0.state == .failed }.count }
    var current: Item? { items.first { $0.state == .running } }
    /// 1-based position of the one installing now, for "Reinstalling 3 of 8".
    var position: Int { (items.firstIndex { $0.state == .running } ?? doneCount) + 1 }
    var isActive: Bool { !finished && paused == nil }
}
