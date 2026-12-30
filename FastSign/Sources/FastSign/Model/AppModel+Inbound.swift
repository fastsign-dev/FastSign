import Foundation

/// Files and links FastSign is opened with.
extension AppModel {
    func handle(url: URL) {
        if showEarlyAccess {
            // A sheet can't open over another: the note goes first, then the link carries on.
            showEarlyAccess = false
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                handle(url: url)
            }
            return
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if FileTypes.appExtensions.contains(ext) {
                Task { await importIPA(url) }
            } else if FileTypes.certificateExtensions.contains(ext) {
                openCertificateFiles([url])
            } else {
                importError = "FastSign opens .ipa apps and certificate files (.zip, .p12, .mobileprovision)."
            }
            return
        }
        guard let scheme = url.scheme?.lowercased() else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } },
                               uniquingKeysWith: { first, _ in first })
        let host = url.host()?.lowercased() ?? ""
        switch scheme {
        case "fastsign", "altstore", "sidestore", "feather":
            // fastsign://import-certificate?p12=&mobileprovision=&password=, fastsign://source?url=...,
            // altstore://source?url=..., feather://source/<url>
            if host == "import-certificate", CertificateLink.schemes.contains(scheme) {
                openCertificateLink(url)
            } else if ["source", "add-source", "addsource", "addrepo"].contains(host) || host.hasPrefix("addrepo=") {
                // Add Source checks the link and asks before adding anything (SourceLink reads every form).
                sourceLink = SourceLinkRequest(text: url.absoluteString)
            } else if host == "app", let id = query["bundleID"] ?? query["id"] {
                pendingAppBundleID = id
                tab = .browse
            } else if host == "nexrevokedns", scheme == "fastsign" {
                askAboutDNS(uid: query["uid"] ?? "")
            }
        default:
            break
        }
    }

    /// An app opened from somewhere else. Show its page right away and fill it in once we've read the file.
    func importIPA(_ url: URL) async {
        let key = UUID().uuidString
        imports[key] = .reading
        push(AppRoute(groupKey: "", local: key))
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let (local, inspection) = try await engine.importIPA(url)
            imports[key] = .ready(ImportedApp(local: local, inspection: inspection))
        } catch {
            failImport(key, error)
        }
    }

    /// A Library record's kept IPA (AppRoute(record:in:)), read again when its page opens.
    func readImport(_ key: String) async {
        guard imports[key] == nil else { return }
        guard let file = ImportedIPA.file(key) else {
            return failImport(key, EngineError(message: "This app's file is no longer on this \(Device.name). Open the IPA again."))
        }
        imports[key] = .reading
        do {
            imports[key] = .ready(ImportedApp(local: file, inspection: try await engine.inspect(file)))
        } catch {
            failImport(key, error)
        }
    }

    /// The page closes itself, then the alert comes. The engine already explains what's wrong.
    private func failImport(_ key: String, _ error: Error) {
        warn()
        imports[key] = .failed
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            imports[key] = nil
            importError = (error as NSError).localizedDescription
        }
    }
}
