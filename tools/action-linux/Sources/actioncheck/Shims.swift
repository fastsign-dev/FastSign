import Foundation

// Just enough of AppModel and CatalogueStore for these tests, without SwiftUI. Everything that decides something is the
// app's own code.

enum Workspace {
    static func copy(_ bundleID: String) -> (installed: Bool?, teamID: String?, version: String?) { (nil, nil, nil) }
}

struct InstallRequest {
    var bundleID: String
    var options: SignOptions
    var app: String?
    var build: CatalogueBuild
}

struct InstallSession {
    var request: InstallRequest
    var isRunning = true
}

/// Who signed the copy you have. The real one also knows certificates you've removed.
struct AppSigner { var key: String }

enum CertificateFan {
    static func usable(_ c: Certificate) -> Bool { c.revoked != true && c.expires > Date() }
}

enum CustomiseRules { static func isValidVersion(_ text: String) -> Bool { !text.isEmpty } }

enum Pass {
    static func holder(_ c: Certificate) -> String { c.teamName }
}

extension Certificate.Kind { var title: String { rawValue } }

final class CatalogueStore {
    let groups: [String: AppGroup]
    let aliases: [String: String]
    init(_ builds: [CatalogueBuild]) {
        groups = Grouping.groups(builds)
        aliases = Grouping.aliases(builds, groups: groups)
    }
    func group(for bundleID: String) -> AppGroup? {
        let key = bundleID.lowercased()
        return groups[key] ?? aliases[key].flatMap { groups[$0] }
    }
    func variant(of build: CatalogueBuild) -> String? { group(for: build.groupKey)?.variant(of: build) }
}

final class AppModel {
    let catalogue: CatalogueStore
    var library: [InstalledApp] = []
    var installedBundles = Set<String>()
    var saved: [String: SignOptions] = [:]
    var activeCertificate: Certificate?
    var certificates: [Certificate] = []
    var session: InstallSession?
    var showInstallSheet = false
    var certificateIDError: String?

    init(_ builds: [CatalogueBuild]) { catalogue = CatalogueStore(builds) }

    var isBusy: Bool { session?.isRunning == true }
    func session(for bundleID: String) -> InstallSession? {
        guard let session, session.request.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame else { return nil }
        return session
    }
    func record(for bundleID: String) -> InstalledApp? { InstalledApp.index(library)[bundleID.lowercased()] }
    func signer(for app: InstalledApp) -> AppSigner { AppSigner(key: app.certificateID ?? "unknown") }
    func isInstalled(_ id: String) -> Bool { record(for: id).map(isInstalled(record:)) ?? false }
    func isOwnFile(_ file: URL, bundleID: String) -> Bool { false }
    func isInstalled(record app: InstalledApp) -> Bool { installedBundles.contains(app.installedBundleID) }
    func customisation(for id: String) -> SignOptions { saved[id.lowercased()] ?? SignOptions() }
    func request(for build: CatalogueBuild, options: SignOptions? = nil) -> InstallRequest {
        InstallRequest(bundleID: build.bundleID, options: options ?? customisation(for: build.bundleID), app: build.groupKey, build: build)
    }
    func get(_ build: CatalogueBuild) { start(request(for: build)) }
    func start(_ request: InstallRequest) { session = InstallSession(request: request) }

    /// What iOS ends up with: the ID in the IPA, or the one we signed it with.
    func land(ipaID: String) {
        guard let request = session?.request else { return }
        session = nil
        let installedID = request.options.bundleID ?? ipaID
        let whose = InstalledApp.identity(bundleID: request.bundleID, app: request.app, options: request.options,
                                          installedID: installedID, groupFor: catalogue.group(for:))
        library.removeAll { $0.installedBundleID.caseInsensitiveCompare(installedID) == .orderedSame }
        library.insert(InstalledApp(installedBundleID: installedID, originalBundleID: whose.original,
                                    canonicalBundleID: whose.canonical, name: request.build.rawName,
                                    variant: catalogue.variant(of: request.build), version: request.build.version,
                                    downloadURL: request.build.downloadURL, secondCopy: whose.isCopy, installedAt: Date(),
                                    certificateID: certificate(for: request.options)?.id, options: request.options), at: 0)
        installedBundles.insert(installedID)
    }

    func update(for app: InstalledApp) -> CatalogueBuild? {
        app.group(catalogue.group(for:))?.update(from: app.version, variant: app.variant, tweak: app.tweak)
    }
}

enum SelfUpdateLive {
    static let runningVersion = (short: "1.0", build: "1")
}
