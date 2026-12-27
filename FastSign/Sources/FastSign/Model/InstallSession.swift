import Foundation
import Observation
import SwiftUI

/// What we are installing, independent of where it came from.
struct InstallRequest: Hashable, Sendable {
    var source: AppSource
    var title: String               // app name shown in Apple's prompt and on our screens
    var subtitle: String?           // variant ("YTKACE 1.2.2")
    var bundleID: String            // original bundle ID (catalogue or IPA)
    var version: String
    var sizeBytes: Int64?
    var iconURL: URL?
    var iconPNG: Data?
    var sourceName: String?
    var downloadURL: URL?           // for updates later
    var options: SignOptions
    /// The catalogue's app this build is filed under (CatalogueBuild.groupKey). nil for a file.
    var app: String? = nil
    /// A newer FastSign over the running one (SelfUpdateModel). Never in the Library.
    var isSelfUpdate = false
    /// Return to Stable: the older version this self-update may install.
    var returningTo: SelfUpdate.Version?
}

/// One Get, as the screens see it.
///
/// Rows should only read `isRunning`, because `stage` and `progress` change all the time. That way a download redraws
/// one view and not every Get button.
@MainActor
@Observable
final class InstallSession: Identifiable {
    let id = UUID()
    let request: InstallRequest
    let isFirstInstall: Bool
    let startedAt: Date
    /// The icon it'll have, so yours if you picked one. `largeIcon` is the big file of that.
    let iconURL: URL?, iconPNG: Data?, largeIcon: URL?
    /// The certificate it's being signed with, for the record.
    @ObservationIgnored var signer: Certificate?

    private(set) var stage: InstallStage = .queued
    /// Stage-weighted progress (see `computeProgress`), stored so it's worked out once per tick.
    private(set) var progress: Double = 0
    /// Whether to show the new signing screen. Decided once, so it doesn't change halfway.
    let usesSigningScreen: Bool
    /// The app is here and signing has begun, by Burrow unless `isClassic`.
    private(set) var isSigning = false
    private(set) var isClassic = false
    /// Every file is signed: how many, and how long that took. Measured on this install.
    private(set) var signed: Signed?
    struct Signed: Equatable, Sendable {
        var files: Int, seconds: Double
        /// On the clock frames are timed by.
        var at = ProcessInfo.processInfo.systemUptime
    }
    /// The share of the app Burrow has hashed, for the signing screen's picture. On any thread.
    @ObservationIgnored var hashed: @Sendable () -> Double? = { nil }
    #if DEBUG
    /// A lens holds the signing screen's wave here.
    @ObservationIgnored var frozenWave: Double?
    #endif

    func hear(_ news: SigningNews) {
        switch news {
        case .began: isSigning = true
        case .classic: isClassic = true; signed = nil
        case .signed(let files, let seconds): signed = Signed(files: files, seconds: seconds)
        }
    }

    /// Only changes twice, so rows don't keep redrawing.
    private(set) var isRunning = true
    private(set) var isDone = false
    private(set) var failure: InstallFailure?
    /// You can cancel until iOS starts. If you turn down Apple's prompt iOS doesn't tell us, and nothing else can
    /// install until this one's gone.
    private(set) var canCancel = true
    private(set) var downloaded = false        // a download stage was seen (remote source)
    private(set) var downloadTotal: Int64?
    /// The engine's notes for the done screen (for example, encrypted extensions removed).
    private(set) var notes: [String] = []
    /// "You can leave FastSign." Usually depends on the size, see `mayLeaveHint`.
    @ObservationIgnored var forceLeaveHint = false

    /// Big apps keep going when you leave, so say that for anything over 100 MB.
    var mayLeaveHint: Bool {
        switch stage {
        case .downloading, .preparing, .signing:
            return forceLeaveHint || (request.sizeBytes ?? downloadTotal ?? 0) > 100_000_000
        default: return false
        }
    }

    /// The engine's report for Copy Log. nil in the made-up ones.
    @ObservationIgnored var report: (() -> String?)?

    /// Only read when the log is copied, never in a view body.
    @ObservationIgnored private(set) var log: [String] = []

    /// The last stage before done or failed (the Steps sheet shows where a download stopped).
    @ObservationIgnored private(set) var lastRunningStage: InstallStage = .queued

    // About 15 updates a second is plenty. The last one always gets through, so it doesn't get stuck on an old number.
    static let tickInterval = Duration.milliseconds(66)
    @ObservationIgnored private var lastTick: ContinuousClock.Instant?
    @ObservationIgnored private var pendingTick: InstallStage?
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    /// When each step started and ended.
    private(set) var timings: [DetailStep: StepTiming] = [:]
    /// The detail step that was running when the install failed.
    private(set) var failedDetail: DetailStep?
    /// When the session ended (done or failed).
    private(set) var endedAt: Date?

    init(request: InstallRequest, isFirstInstall: Bool, startedAt: Date = Date(), usesSigningScreen: Bool = BurrowSigner.enabled) {
        self.usesSigningScreen = usesSigningScreen
        self.request = request
        self.isFirstInstall = isFirstInstall
        self.startedAt = startedAt
        (iconURL, iconPNG) = AppModel.icon(for: request)
        largeIcon = request.options.iconID.map { CustomIcon.folder($0).appendingPathComponent(CustomIcon.large) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Everything from the engine comes in here. New stages show right away, numbers only 15 times a second.
    func receive(_ next: InstallStage) {
        let now = ContinuousClock.now
        if let kind = next.tickKind, kind == stage.tickKind, let last = lastTick, now - last < Self.tickInterval {
            pendingTick = next
            if flushTask == nil {
                let due = last + Self.tickInterval
                flushTask = Task { [weak self] in
                    try? await Task.sleep(until: due, clock: .continuous)
                    guard let self, !Task.isCancelled else { return }
                    self.flushTask = nil
                    guard self.isRunning, let tick = self.pendingTick else { return }
                    self.pendingTick = nil
                    self.lastTick = .now
                    withAnimation(Theme.smooth) { self.apply(tick) }
                }
            }
            return
        }
        lastTick = now
        withAnimation(Theme.smooth) { apply(next) }
    }

    func apply(_ next: InstallStage, at now: Date = Date()) {
        if next.tickKind == nil || next.tickKind != stage.tickKind {
            // A newer stage supersedes any held-back tick.
            flushTask?.cancel()
            flushTask = nil
            pendingTick = nil
        }
        noteTiming(next, at: now)
        log.append(String(format: "%7.2f s  ", now.timeIntervalSince(startedAt)) + describe(next))
        if case .failed = next {
            noteFailureProgress()
            noteFailureStep()
        }
        switch next {
        case .downloading(_, let total):
            downloaded = true
            if let total { downloadTotal = total }
        case .done(_, let doneNotes):
            if notes != doneNotes { notes = doneNotes }
        default: break
        }
        if !next.isFinal { lastRunningStage = next }
        stage = next
        progress = computeProgress
        let running: Bool, done: Bool
        switch next {
        case .done: running = false; done = true; if failure != nil { failure = nil }   // it can land after a failure
        case .failed(let failed): running = false; done = false; if failure != failed { failure = failed }
        default: running = true; done = false
        }
        if isRunning != running { isRunning = running }
        if isDone != done { isDone = done }
        let early: Bool
        switch next {
        case .queued, .downloading, .preparing, .signing, .verifying, .openingPrompt, .waitingForApproval: early = true
        default: early = false
        }
        if canCancel != early { canCancel = early }
    }

    // MARK: Steps sheet timings

    /// The full step list (Steps sheet). The main screen shows one live line instead.
    enum DetailStep: Int, CaseIterable, Sendable { case download, prepare, sign, verify, approve, install }
    struct StepTiming: Equatable, Sendable { var start: Date; var end: Date? }

    private func detailStep(_ stage: InstallStage) -> DetailStep? {
        switch stage {
        case .downloading: .download
        case .preparing: .prepare
        case .signing: .sign
        case .verifying: .verify
        case .openingPrompt, .waitingForApproval: .approve
        case .installing, .waitingForIOS, .waitingForClose: .install
        case .queued, .done, .failed: nil
        }
    }

    private func noteTiming(_ next: InstallStage, at now: Date) {
        let current = detailStep(stage)
        let upcoming = detailStep(next)
        guard current != upcoming || next.isFinal else { return }
        if let current, timings[current]?.end == nil { timings[current]?.end = now }
        if let upcoming, timings[upcoming] == nil { timings[upcoming] = StepTiming(start: now) }
        if case .failed = next { failedDetail = current }
        // It landed after a failure: the step that failed took until now.
        if case .done = next, let failed = failedDetail { timings[failed]?.end = now; failedDetail = nil }
        if next.isFinal { endedAt = now }
    }

    /// Which detail steps this install has (Download only for remote sources).
    var detailSteps: [DetailStep] {
        if case .local = request.source, !downloaded { return DetailStep.allCases.filter { $0 != .download } }
        return DetailStep.allCases
    }

    enum DetailState: Equatable { case waiting, active, done, failed }

    func detailState(_ step: DetailStep) -> DetailState {
        if failedDetail == step { return .failed }
        guard let timing = timings[step] else { return .waiting }
        if timing.end != nil { return .done }
        return isRunning ? .active : .waiting
    }

    func detailLabel(_ step: DetailStep) -> String {
        switch step {
        case .download: "Download"
        case .prepare: "Prepare"
        case .sign: "Sign on this \(Device.name)"
        case .verify: "Verify"
        case .approve: "Apple's prompt"
        case .install: "Install"
        }
    }

    /// The number next to a step: live while it runs, then how long it took.
    func detailValue(_ step: DetailStep) -> String {
        if detailState(step) == .active { return liveFigure ?? "" }
        guard let timing = timings[step], let end = timing.end else { return "" }
        if detailState(step) == .failed, step == .download,
           case .downloading(let received, let total) = lastRunningStage, let total {
            return Fmt.part(received, of: total)
        }
        return Fmt.seconds(end.timeIntervalSince(timing.start))
    }

    /// The moving figure of a download, signing or install stage; nil for other stages.
    private var liveFigure: String? {
        switch stage {
        case .downloading(let received, let total):
            if let total, total > 0 { return Fmt.part(received, of: total) }
            return Fmt.size(received)
        case .signing(let fraction?), .installing(let fraction?), .waitingForClose(let fraction?): return "\(Int((fraction * 100).rounded()))%"
        default: return nil
        }
    }

    /// Seconds from the tap to the end (done or failed), or so far.
    var elapsed: Double { (endedAt ?? Date()).timeIntervalSince(startedAt) }

    // MARK: The one live status line

    /// SF label of the status line under the name.
    var statusLabel: String {
        switch stage {
        case .queued: "Getting ready"
        case .downloading: "Downloading"
        case .preparing: "Preparing"
        case .signing: "Signing on this \(Device.name)"
        case .verifying: "Checking the signature"
        case .openingPrompt: "Opening Apple's prompt"
        case .waitingForApproval: "Tap Install in Apple's prompt"
        case .waitingForIOS: "Waiting for iOS"
        case .installing, .waitingForClose: "Installing to Home Screen"
        case .done: "Installed in"
        case .failed: "Stopped after"
        }
    }

    /// Plex number after the label, or "" for none.
    var statusValue: String {
        switch stage {
        case .done(let seconds, _): Fmt.seconds(seconds)
        case .failed: Fmt.seconds(elapsed)
        default: liveFigure ?? ""
        }
    }

    // MARK: Honest progress

    /// Every stage gets its own part of the ring, and only real progress moves it. No fake animation.
    private var computeProgress: Double {
        let pre = downloaded ? 0.30 : 0.0      // download band, only when there is one
        let signEnd = downloaded ? 0.55 : 0.45
        let approval = signEnd + 0.05
        switch stage {
        case .queued: return 0
        case .downloading(let received, let total):
            guard let total, total > 0 else { return 0 }
            return pre * min(1, Double(received) / Double(total))
        case .preparing: return pre + 0.02
        case .signing(let fraction): return pre + 0.05 + (signEnd - pre - 0.05) * (fraction ?? 0)
        case .verifying: return signEnd
        case .openingPrompt: return signEnd + 0.025
        case .waitingForApproval: return approval
        case .waitingForIOS: return approval
        case .installing(let fraction), .waitingForClose(let fraction): return approval + (1 - approval) * min(1, fraction ?? 0)
        case .done: return 1
        case .failed: return progressBeforeFailure
        }
    }
    @ObservationIgnored private var progressBeforeFailure: Double = 0

    private func noteFailureProgress() {
        if !isDone { progressBeforeFailure = progress }
    }

    /// The three steps on the install screen.
    enum Step: Int, CaseIterable { case sign, approve, install }
    enum StepState: Equatable { case waiting, active, done }

    func state(of step: Step) -> StepState {
        let current: Step
        switch stage {
        case .queued, .downloading, .preparing, .signing, .verifying: current = .sign
        case .openingPrompt, .waitingForApproval: current = .approve
        case .installing, .waitingForIOS, .waitingForClose: current = .install
        case .done: return .done
        case .failed: return step.rawValue < failedStep.rawValue ? .done : .waiting
        }
        if step.rawValue < current.rawValue { return .done }
        return step == current ? .active : .waiting
    }
    @ObservationIgnored private var failedStep: Step = .sign

    private func noteFailureStep() {
        switch stage {
        case .openingPrompt, .waitingForApproval: failedStep = .approve
        case .installing, .waitingForIOS, .waitingForClose: failedStep = .install
        case .failed: break
        default: failedStep = .sign
        }
    }

    func label(for step: Step) -> String {
        switch step {
        case .sign:
            switch stage {
            case .queued: return "Getting ready"
            case .downloading: return "Downloading"
            case .preparing, .signing, .verifying: return "Signing on \(Device.name)"
            default: return "Signed on \(Device.name)"
            }
        case .approve: return stage == .openingPrompt ? "Opening Apple's prompt" : "Tap Install in Apple's prompt"
        case .install:
            if isDone { return "Installed to Home Screen" }
            if stage == .waitingForIOS { return "Waiting for iOS" }
            return stage.isWaitingForClose ? "Close the app to finish" : "Installing to Home Screen"
        }
    }

    private func describe(_ stage: InstallStage) -> String {
        func fraction(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "-" }
        return switch stage {
        case .queued: "queued"
        case .downloading(let received, let total): "downloading \(received)/\(total.map(String.init) ?? "?")"
        case .preparing: "preparing"
        case .signing(let value): "signing \(fraction(value))"
        case .verifying: "verifying"
        case .openingPrompt: "opening Apple's prompt"
        case .waitingForApproval: "waiting for approval"
        case .installing(let value): "installing \(fraction(value))"
        case .waitingForIOS: "waiting for iOS to start"
        case .waitingForClose(let value): "waiting for the old copy to close \(fraction(value))"
        case .done(let seconds, let notes): "done in \(seconds) s" + notes.map { "\n" + $0 }.joined()
        case .failed(let failure): "failed: \(failure.title). \(failure.reason)\n\(failure.log)"
        }
    }

    var logText: String {
        (["FastSign install log", "\(request.title) \(request.version) (\(request.bundleID))"] + log).joined(separator: "\n")
    }
}

extension InstallStage {
    var isFinal: Bool {
        switch self {
        case .done, .failed: true
        default: false
        }
    }

    var isWaitingForClose: Bool {
        if case .waitingForClose = self { return true }
        return false
    }

    /// Stages that repeat with a moving figure (throttled); nil for one-off stages.
    var tickKind: Int? {
        switch self {
        case .downloading: 1
        case .signing: 2
        case .installing: 3
        default: nil
        }
    }
}
