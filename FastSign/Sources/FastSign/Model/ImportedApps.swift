import Foundation

/// An app from a file. Everything here works with builds, so we pretend it's one, with the file as its download.
struct ImportedApp: Hashable {
    let local: URL
    let inspection: AppInspection
    /// Worked out once: AppGroup's init does real work and the page reads it on every render.
    let group: AppGroup

    init(local: URL, inspection: AppInspection) {
        self.local = local
        self.inspection = inspection
        // Nobody listed its tweaks, so go by the libraries it loads. A framework may be anything, so those only count if
        // we know them.
        let files = inspection.injectedLibraries
        let facts = files.isEmpty ? nil : BuildFacts(injected: files, tweaks: files.filter { $0.hasSuffix(".dylib") })
        let build = CatalogueBuild(rawName: inspection.name, bundleID: inspection.bundleID, developer: "",
                                   version: inspection.version, date: "", size: inspection.sizeBytes,
                                   minOS: inspection.minimumOS.isEmpty ? nil : inspection.minimumOS, iconURL: nil,
                                   downloadURL: local, sourceName: "Imported", sourceURL: nil, appURL: nil,
                                   pickNote: nil, feedID: nil, displayName: inspection.name, facts: facts)
        group = AppGroup(id: inspection.bundleID.lowercased(), name: inspection.name, builds: [build])
    }

    var build: CatalogueBuild { group.builds[0] }
}

enum ImportState: Hashable {
    case reading
    case ready(ImportedApp)
    case failed
}

extension AppRoute {
    /// The page for something in Library. An imported app opens from its own file. If you're here for an update, that
    /// comes from a source.
    @MainActor init(record app: InstalledApp, in catalogue: CatalogueStore, buildID: String? = nil) {
        let kept = buildID == nil && ImportedIPA.file(app.importedIPA) != nil ? app.importedIPA : nil
        let key = catalogue.group(for: app)?.id ?? (app.canonicalBundleID ?? app.originalBundleID).lowercased()
        self.init(groupKey: key, buildID: buildID, local: kept)
    }
}

extension AppModel {
    func importedApp(_ key: String?) -> ImportedApp? {
        guard let key, case .ready(let app) = imports[key] else { return nil }
        return app
    }

    /// On top of whichever tab is showing, so an import never pulls the user somewhere else.
    func push(_ route: AppRoute) {
        switch tab {
        case .browse: browsePath.append(route)
        case .library: libraryPath.append(route)
        case .search: pendingSearchRoute = route
        case .category(let slug): categoryPaths[slug, default: []].append(route)
        }
    }

    /// Signs an imported app while you're still looking at it. `draft` is what you've picked, once you stop changing
    /// things.
    func signAhead(_ build: CatalogueBuild, draft: SignOptions?) async {
        guard build.downloadURL.isFileURL, !isBusy, draft != nil || !isOwnFile(build.downloadURL, bundleID: build.bundleID) else { return }
        if draft != nil {
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled || isBusy { return }
        }
        let options = importedRequest(build, options: draft).options
        await engine.signAhead(build.downloadURL, options: options, certificateID: certificate(for: options)?.id)
    }

    /// Get for an imported app. Uses our copy of the file and the icon inside it.
    func importedRequest(_ build: CatalogueBuild, options: SignOptions?) -> InstallRequest {
        let options = options ?? rememberedOptions(for: build.bundleID)
        let icon = imports.values.lazy.compactMap { state -> Data? in
            guard case .ready(let app) = state, app.local == build.downloadURL else { return nil }
            return app.inspection.iconPNG
        }.first
        return InstallRequest(source: .local(build.downloadURL), title: options.displayName ?? build.rawName,
                              subtitle: nil, bundleID: build.bundleID, version: build.version,
                              sizeBytes: build.size, iconURL: nil, iconPNG: icon, sourceName: nil,
                              downloadURL: nil, options: options)
    }
}
