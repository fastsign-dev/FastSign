import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file someone picked. We make our own copy, because iOS takes the original away again.
struct StagedFile: Hashable, Sendable {
    var url: URL
    var name: String
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var isZip: Bool { ext == "zip" || ext == "esigncert" }
    var isIdentity: Bool { ["p12", "pfx", "pem", "key"].contains(ext) }
    var isProfile: Bool { ext == "mobileprovision" || ext == "provisionprofile" }
    /// A picked folder, staged as a copy of just the files worth reading (IntakeFolder).
    var isFolder = false
}

/// Add Certificate's private copies of the files it was given.
enum CertStaging {
    static var root: URL {
        FileManager.default.temporaryDirectory.appending(path: "CertificateImport", directoryHint: .isDirectory)
    }

    /// Copies the files under their own names, because sometimes the password is in there ("pass 1234.p12"). If we
    /// can't copy one, pass it on anyway so we can say what's wrong with it. From a folder we only take what we need.
    /// This is our only chance to read it.
    nonisolated static func stage(_ urls: [URL]) -> [StagedFile] {
        var out: [StagedFile] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var staged: URL?
            var error: NSError?
            if IntakeFolder.isFolder(url) {
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readURL in
                    staged = copyFolder(readURL, name: url.lastPathComponent)
                }
                out.append(StagedFile(url: staged ?? url, name: url.lastPathComponent, isFolder: true))
                continue
            }
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readURL in
                let size = (try? readURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= CertificateIntake.maxInputBytes else { return }
                staged = copy(readURL, name: url.lastPathComponent)
            }
            if staged != nil, url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
            out.append(StagedFile(url: staged ?? url, name: url.lastPathComponent))
        }
        return out
    }

    nonisolated private static func copy(_ url: URL, name: String) -> URL? {
        let dir = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appending(path: name.isEmpty ? "file" : name)
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch { return nil }
    }

    /// Copies what we need from a folder. nil if that didn't work.
    nonisolated private static func copyFolder(_ url: URL, name: String) -> URL? {
        let entries = IntakeFolder.entries(url)
        let dest = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            .appending(path: name.isEmpty ? "folder" : name, directoryHint: .isDirectory)
        let fm = FileManager.default
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) } catch { return nil }
        for entry in entries {
            let to = dest.appending(path: entry.relative)
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: entry.url, to: to)
        }
        return dest
    }

    /// A dropped file. Only there while this runs, so copy it.
    nonisolated static func stage(_ provider: NSItemProvider, then done: @escaping @Sendable (StagedFile?) -> Void) {
        let types = provider.registeredTypeIdentifiers
        let type = types.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
        let suggested = provider.suggestedName
        _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            guard let url else { done(nil); return }
            var name = url.lastPathComponent
            if let suggested, !suggested.isEmpty, (name as NSString).pathExtension.isEmpty || name.hasPrefix(".") {
                name = suggested + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
            }
            done(copy(url, name: name).map { StagedFile(url: $0, name: name) })
        }
    }

    /// Waits for all the dropped files, then hands over whatever worked.
    nonisolated static func stage(_ providers: [NSItemProvider], then done: @escaping @Sendable ([StagedFile]) -> Void) {
        let collector = StagedFileCollector(expected: providers.count, done: done)
        for provider in providers { stage(provider) { collector.add($0) } }
    }

    /// Only the given copies: files staged for the next pass may already sit beside them.
    nonisolated static func remove(_ files: [StagedFile]) {
        for file in files where file.url.path.hasPrefix(root.path) {
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        }
    }

    /// Our copies hold private keys: gone as soon as the sheet closes.
    nonisolated static func clear() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Gathers files from several drag providers, then hands them over once.
private final class StagedFileCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [StagedFile] = []
    private var remaining: Int
    private let done: @Sendable ([StagedFile]) -> Void

    init(expected: Int, done: @escaping @Sendable ([StagedFile]) -> Void) {
        remaining = expected
        self.done = done
    }

    func add(_ file: StagedFile?) {
        lock.lock()
        if let file { files.append(file) }
        remaining -= 1
        let finished = remaining == 0 ? files : nil
        lock.unlock()
        if let finished { done(finished) }
    }
}

/// What Add Certificate is showing. The engine gives one answer at the end, so the four checks spin until then.
@MainActor
@Observable
final class CertImportFlow {
    enum Phase: Equatable {
        case empty
        case checking
        case choosing([CertificateCandidate], CertificateImportFound)
        case problem(CertificateImportProblem)
        case minted(Certificate, CertificateImportReport)
    }

    typealias Importer = @MainActor (CertificateImportRequest) async -> CertificateImportResult

    var phase: Phase = .empty
    /// Bumps on every problem shown, so a repeated wrong password still buzzes.
    private(set) var problemCount = 0
    private(set) var files: [StagedFile] = []
    /// Pasted certificate links. Go along with the files.
    private(set) var links: [URL] = []
    /// The engine asked for a password at least once, so it's sent from now on.
    private(set) var passwordAsked = false
    var password = ""
    /// Typed passwords that opened a .p12 while another stayed locked. Sent every time, so unlocking the next one
    /// doesn't lock the last one again.
    private(set) var unlockedWith: [String] = []
    /// The typed password was refused and hasn't been edited since (red rim, dots kept).
    var passwordRefused = false
    /// Unlocking in place: the password screen stays while the engine checks.
    private(set) var unlocking = false
    /// The candidate in front of the choose deck.
    var selected: String?
    private(set) var choice: String?
    /// The one you picked, so its name stays there while we save it.
    private(set) var chosen: CertificateCandidate?
    private(set) var skipLocked = false

    /// Who does the work: the real thing, or a script for screenshots.
    var importer: Importer?
    #if DEBUG
    /// Lens fixtures: no engine, no files on disk, never a real certificate.
    var isLens = false
    var lensUDID: String?? = nil
    /// Run the script as soon as the sheet appears (cert-minted plays the print).
    var lensAutoRun = false
    /// Stops the added animation this many ms in, to look at it.
    var lensStop: Int?

    /// A name ending in "/" is a folder.
    func setLens(files names: [String], links: [URL] = [], phase: Phase, password: String = "", asked: Bool = false) {
        isLens = true
        files = names.map { entry in
            let folder = entry.hasSuffix("/")
            let name = folder ? String(entry.dropLast()) : entry
            return StagedFile(url: URL(fileURLWithPath: "/lens").appending(path: name), name: name, isFolder: folder)
        }
        self.links = links
        self.phase = phase
        self.password = password
        passwordAsked = asked
        passwordRefused = problem?.kind == .wrongPassword
        if case .choosing(let candidates, _) = phase { selected = Self.preferred(candidates) }
    }
    #endif

    private var generation = 0
    /// The import in flight, so leaving the sheet can stop it before it saves.
    @ObservationIgnored private var importTask: Task<CertificateImportResult, Never>?

    // MARK: Derived

    var mintedCertificate: Certificate? { if case .minted(let cert, _) = phase { cert } else { nil } }
    var isMinted: Bool { mintedCertificate != nil }
    var problem: CertificateImportProblem? { if case .problem(let p) = phase { p } else { nil } }
    var asksPassword: Bool { [.needsPassword, .wrongPassword].contains(problem?.kind) }
    var hasZip: Bool { files.contains(where: \.isZip) }
    var hasInput: Bool { !files.isEmpty || !links.isEmpty }

    /// This device's ID, only when certain (DeviceContext).
    var udid: String? {
        #if DEBUG
        if let lensUDID { return lensUDID }
        #endif
        return DeviceContext.current.udid
    }

    /// What the engine found so far, for the Certificate and Profile fields.
    var found: CertificateImportFound {
        switch phase {
        case .problem(let problem): problem.found
        case .choosing(_, let found): found
        case .minted(_, let report): report.found
        case .empty, .checking: CertificateImportFound()
        }
    }

    // MARK: Actions

    /// Adds to what's there already (the .p12 now, the profile later), then checks again.
    func add(_ new: [StagedFile]) async {
        guard !new.isEmpty else { return }
        await addInput {
            for file in new where !files.contains(where: { $0.url == file.url }) { files.append(file) }
        }
    }

    /// A pasted link starts afresh or joins what's already picked, like files do.
    func add(links new: [URL]) async {
        guard !new.isEmpty else { return }
        await addInput {
            for link in new where !links.contains(link) { links.append(link) }
        }
    }

    private func addInput(_ append: () -> Void) async {
        if let problem, !problem.keepsFiles { resetFiles() }
        if isMinted { return }
        append()
        skipLocked = false
        choice = nil
        await run()
    }

    /// Something's wrong before we've even started, like nothing to paste.
    func show(_ problem: CertificateImportProblem) {
        generation += 1
        unlocking = false
        problemCount += 1
        withAnimation(Theme.smooth) { phase = .problem(problem) }
    }

    func unlock() async {
        guard !password.isEmpty else { return }
        passwordRefused = false
        await run(inPlace: true)
    }

    func skipLockedCertificate() async {
        skipLocked = true
        await run()
    }

    func useSelected() async {
        guard let selected else { return }
        if case .choosing(let candidates, _) = phase { chosen = candidates.first { $0.id == selected } }
        choice = selected
        await run()
    }

    func retry() async { await run() }

    /// The sheet closed. Stop, or undo it if it was just saved.
    func abandon() {
        importTask?.cancel()
        importTask = nil
    }

    func cancel() {
        reset()
        phase = .empty
    }

    func startAgain() {
        reset()
        withAnimation(Theme.smooth) { phase = .empty }
    }

    private func reset() {
        abandon()
        generation += 1
        unlocking = false
        resetFiles()
    }

    private func resetFiles() {
        let old = files
        files = []
        links = []
        chosen = nil
        password = ""
        unlockedWith = []
        passwordAsked = false
        passwordRefused = false
        selected = nil
        choice = nil
        skipLocked = false
        #if DEBUG
        if isLens { return }
        #endif
        CertStaging.remove(old)
    }

    private func run(inPlace: Bool = false) async {
        guard let importer, hasInput else { return }
        generation += 1
        let current = generation
        if inPlace { unlocking = true } else { withAnimation(Theme.smooth) { phase = .checking } }
        let request = CertificateImportRequest(files: files.map(\.url), links: links,
                                               password: passwordAsked ? password : nil, choice: choice,
                                               skipLocked: skipLocked, passwords: unlockedWith)
        let task = Task { await importer(request) }
        importTask = task
        let result = await task.value
        guard current == generation else { return }
        importTask = nil
        unlocking = false
        apply(result)
    }

    private func apply(_ result: CertificateImportResult) {
        switch result {
        case .ready(let cert, let report):
            phase = .minted(cert, report)   // the sheet runs the print on this change
        case .choose(let candidates, let found):
            selected = Self.preferred(candidates)
            withAnimation(Theme.smooth) { phase = .choosing(candidates, found) }
        case .problem(let problem):
            let sent = passwordAsked ? password : ""
            if problem.kind == .needsPassword || problem.kind == .wrongPassword { passwordAsked = true }
            passwordRefused = problem.kind == .wrongPassword
            if problem.kind == .needsPassword {
                // Asked again after a typed password: that one worked, another .p12 is still locked.
                if !sent.isEmpty, !unlockedWith.contains(sent) { unlockedWith.append(sent) }
                password = ""
            }
            if !problem.keepsFiles && problem.kind != .couldNotSave && problem.kind != .linkUnreachable {
                // Start again from the next pick, but keep showing which file it was until then.
                files = []
                links = []
                passwordAsked = false
                unlockedWith = []
                choice = nil
                skipLocked = false
            }
            problemCount += 1
            withAnimation(Theme.smooth) { phase = .problem(problem) }
        }
    }

    /// The candidate the deck opens on: the engine's recommendation, else the first.
    private static func preferred(_ candidates: [CertificateCandidate]) -> String? {
        candidates.first(where: \.recommended)?.id ?? candidates.first?.id
    }
}

// MARK: - Words

extension Certificate.Kind {
    /// Why you'd pick this kind, in words.
    var pickReason: String? {
        switch self {
        case .adHoc, .enterprise, .appStore: "Notifications work"
        case .development: "Allows JIT, no notifications"
        case .unknown: nil
        }
    }
}

extension CertificateCandidate {
    /// The team's name, or the certificate's if there isn't one.
    var holder: String { teamName.isEmpty ? name : teamName }

    /// A Certificate to show this candidate on a pass. Nothing is saved.
    var passCertificate: Certificate {
        Certificate(id: id, name: commonName, teamID: teamID, teamName: holder, kind: kind,
                    applicationIdentifier: "", expires: expires, deviceCount: deviceCount ?? 0,
                    includesThisDevice: includesThisDevice, grantedEntitlements: [], appGroups: [], revoked: revoked,
                    checkedAt: nil)
    }
}

enum CountWord {
    static func of(_ n: Int) -> String {
        switch n {
        case 2: "Two"
        case 3: "Three"
        case 4: "Four"
        case 5: "Five"
        default: "\(n)"
        }
    }
}
