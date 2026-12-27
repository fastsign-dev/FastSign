import Foundation

/// Which certificate signs an app: the one you picked for it, or whichever Library uses. If the picked one is gone,
/// revoked or expired, Library's takes over until it's back.
extension AppModel {
    func pickedCertificate(_ options: SignOptions) -> Certificate? {
        guard let id = options.certificateID else { return nil }
        return certificates.first { $0.id == id && CertificateFan.usable($0) }
    }

    func certificate(for options: SignOptions) -> Certificate? { pickedCertificate(options) ?? activeCertificate }

    func certificate(for app: InstalledApp) -> Certificate? { certificate(for: choices(for: app)) }

    func canSign(_ app: InstalledApp) -> Bool { certificate(for: app).map(CertificateFan.usable) ?? false }

    /// What was picked for an installed app. If it's under the certificate's own ID, look at the app it really is.
    func choices(for app: InstalledApp) -> SignOptions {
        var options = customisation(for: app.installedBundleID)
        if app.options?.certificateApp != nil { options.certificateID = customisation(for: app.originalBundleID).certificateID }
        return options
    }

    /// Whether you've picked something else since it was signed. The certificate only counts if you picked one for this
    /// app. Changing Library's doesn't mean everything has to be signed again.
    func differs(_ remembered: SignOptions, from signed: SignOptions, on app: InstalledApp) -> Bool {
        if let picked = pickedCertificate(remembered), picked.id != signer(for: app).key { return true }
        var remembered = remembered, signed = signed
        remembered.certificateID = nil
        signed.certificateID = nil
        // One that's off isn't in the app either way.
        remembered.tweaks.removeAll { !$0.on }
        signed.tweaks.removeAll { !$0.on }
        return remembered != signed
    }

    /// The type. If you have two that look the same, the profile's name.
    func certificateLabel(_ c: Certificate) -> String {
        let twins = certificates.filter { $0.id != c.id && Pass.holder($0) == Pass.holder(c) && $0.kind == c.kind }
        guard !twins.isEmpty, let name = c.profileName, !name.isEmpty else { return c.kind.title }
        return twins.contains { $0.profileName == name } ? "\(name), \(c.applicationIdentifier)" : name
    }
}
