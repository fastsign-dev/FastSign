import Foundation

/// Clear app files, in Settings. Only what you can get again: certificates, settings, sources and the Library stay.
extension AppModel {
    private nonisolated static var clearable: [URL] { [ImportedIPA.root, BackgroundDownloads.finishedDir] }

    func clearableSize() async -> Int64 {
        let files = await Task.detached(priority: .userInitiated) { LibraryStorage.size(of: Self.clearable) }.value
        return files + IconStore.shared.diskUsage
    }

    /// Some apps in Library can only be reinstalled from the file you gave us.
    var needsImportedFiles: Bool { library.contains { ImportedIPA.file($0.importedIPA) != nil } }

    func clearAppFiles() async {
        guard !isBusy else { return }
        // Burrow keeps the last one open, and then it wouldn't free anything.
        BurrowDesk.shared.clear()
        // A page that's still showing one of them closes.
        let open = Array(imports.keys)
        for key in open { imports[key] = .failed }
        IconStore.shared.clearDisk()
        await Task.detached(priority: .userInitiated) {
            for folder in Self.clearable { LibraryStorage.pruneImports(folder) }
        }.value
        for key in open where imports[key] == .failed { imports[key] = nil }
    }
}
