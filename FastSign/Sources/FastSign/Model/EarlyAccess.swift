import UIKit

/// The note that says FastSign isn't finished, where to complain, and about betas. New people see it on the welcome
/// screen, everyone else gets it once.
extension AppModel {
    /// FastSign's own Discord. The invite never expires.
    static let discordURL = URL(string: "https://discord.gg/nGcyEWYf3Z")!
    private static let earlyAccessKey = "hasSeenEarlyAccessWelcome"

    var hasSeenEarlyAccess: Bool { UserDefaults.standard.bool(forKey: Self.earlyAccessKey) }

    func markEarlyAccessSeen() { UserDefaults.standard.set(true, forKey: Self.earlyAccessKey) }

    /// Whether they still have to see it. If they're getting the welcome screen, it's on there.
    var earlyAccessDue: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "FSLens") != nil || defaults.bool(forKey: "FSSelfUpdateAuto") { return false }
        #endif
        return !hasSeenEarlyAccess && !showOnboarding && !(certificates.isEmpty && !prefs.skippedCertificate)
    }

    /// Shows it if nothing else is up. Otherwise next time.
    func offerEarlyAccess() {
        guard earlyAccessDue, nothingUp else { return }
        showEarlyAccess = true
    }

    var nothingUp: Bool {
        !showEarlyAccess && dnsQuestion == nil && !showInstallSheet && session == nil && !showCertificateSheet && inbound == nil
            && sourceLink == nil && !showSettings && interruptedNotice == nil && importError == nil && certificateIDError == nil
            && selfUpdate.notice == nil && selfUpdate.prompt == nil
    }

    /// Turning Beta updates on in the note asks for the beta straight away.
    func earlyAccessClosed() {
        markEarlyAccessSeen()
        offerDNSSoon()
        if selfUpdate.wantsBeta { Task { await launchSelfUpdateCheck() } }
    }
}
