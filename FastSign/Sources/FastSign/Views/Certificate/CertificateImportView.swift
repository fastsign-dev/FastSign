import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Add Certificate. You start with an empty pass in a sleeve, pick your files, and it fills in while we check them. If
/// it's all good it turns into a real one.
struct CertificateImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let initialFiles: [URL]
    var onDone: (() -> Void)? = nil

    @ViewState private var flow = CertImportFlow()
    @ViewState private var picking = false
    @ViewState private var dropTargeted = false
    @ViewState private var showPassword = false
    @FocusState private var passwordFocused: Bool
    @ViewState private var mint = MintState()
    @ViewState private var passFrame: CGRect = .zero
    @ViewState private var contentHeight: CGFloat = 300
    @ViewState private var actionsHeight: CGFloat = 120
    @ViewState private var topInset: CGFloat = 56
    @ViewState private var landed = false
    @ViewState private var started = false
    /// The blank pass's title block, so the sleeve leaves exactly it showing at any text size.
    @ViewState private var passHeader: CGFloat = 48

    /// #141414 in dark so the pass (#18181a) lifts off it; the grouped background in light.
    static var sheetColor: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 20 / 255, alpha: 1)
            : UIColor.systemGroupedBackground })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                main
                if flow.phase != .empty {
                    below
                        .padding(.top, Theme.groupGap)
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .padding(.horizontal, Theme.margin)
                .padding(.top, Theme.groupGap)
                .padding(.bottom, Theme.margin)
                .background(Self.sheetColor)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .background(Self.sheetColor)
        .navigationTitle("Add Certificate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { CloseButton { if mint.done { land() } else { close() } } }
        }
        .presentationDetents([detent])
        .presentationDragIndicator(.visible)
        .presentationBackground(Self.sheetColor)
        .filePicker(isPresented: $picking, types: FileTypes.certificatePicker, multiple: true) { urls in
            add(urls)
        }
        .onDrop(of: [.fileURL, .data], isTargeted: $dropTargeted) { providers in drop(providers) }
        .onAppear(perform: start)
        .onDisappear(perform: finish)
        .onChange(of: model.incomingCertificateFiles) { _, urls in
            guard !urls.isEmpty else { return }
            model.incomingCertificateFiles = []
            add(urls)
        }
        .onChange(of: model.incomingCertificateLinks) { _, links in
            guard !links.isEmpty else { return }
            model.incomingCertificateLinks = []
            Task { await flow.add(links: links) }
        }
        .onChange(of: flow.isMinted) { _, minted in
            if minted, case .minted(let cert, _) = flow.phase { Task { await printPass(cert) } }
        }
        .onChange(of: flow.asksPassword) { _, asks in if asks { passwordFocused = true } }
        .onChange(of: flow.password) { _, _ in flow.passwordRefused = false }
        .sensoryFeedback(.success, trigger: mint.stamps)
        .sensoryFeedback(trigger: flow.problemCount) { _, _ in
            guard let kind = flow.problem?.kind, ![.needsProfile, .needsP12, .needsPassword].contains(kind) else { return nil }
            return .error
        }
        .animation(Theme.smooth, value: flow.phase)
    }

    /// As tall as what's in it. Empty, checking and added come out the same height, so the sheet stays still from picking
    /// the files to Done.
    private var detent: PresentationDetent {
        if flow.asksPassword { return .large }
        let fit = (topInset + contentHeight + actionsHeight).rounded(.up)
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.first ?? 900
        return fit > screen * 0.85 ? .large : .height(fit)
    }

    // MARK: - Main block (the pass, or the choice deck)

    @ViewBuilder private var main: some View {
        switch flow.phase {
        case .empty:
            sleeved
        case .choosing(let candidates, _):
            chooseDeck(candidates)
        case .checking, .problem, .minted:
            // One view for all three. If they were separate, the pass would flicker when the checks finish.
            printingPass(flow.mintedCertificate)
        }
    }

    // MARK: Empty: the pass in its sleeve

    /// The empty pass with the sleeve in front. You can tap anywhere on it.
    private var sleeved: some View {
        ZStack(alignment: .top) {
            BlankPass(title: nil, subtitle: passSubtitle, onHeader: { passHeader = $0 }) { EmptyView() }
            Button { picking = true } label: {
                CertSleeve(targeted: dropTargeted)
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(CertSleeve.spoken)
            .accessibilityHint("Opens Files")
            .padding(.top, Theme.margin + passHeader + 8)
        }
    }

    private var blankPass: some View {
        BlankPass(title: passTitle, subtitle: passSubtitle, alert: passAlert, targeted: dropTargeted) {
            foot
        }
    }

    @ViewBuilder private var foot: some View {
        if let checks {
            Group {
                if checks.contains(where: { $0.state == .failed }) {
                    PassCheckRow(checks: checks)
                } else {
                    CheckRecap(checks: checks)
                }
            }
            .opacity(mint.footHidden ? 0 : 1)
        } else {
            PassFieldRow(fields: fields)
        }
    }

    private var passTitle: String? {
        if case .minted(let cert, _) = flow.phase { return Pass.holder(cert) }
        return flow.chosen?.holder
    }

    private var passSubtitle: String {
        switch flow.phase {
        case .empty: return "Not added yet"
        case .checking: return flow.chosen?.kind.title ?? "Checking"
        case .minted(let cert, _): return cert.kind.title
        case .choosing: return ""
        case .problem(let p):
            switch p.kind {
            case .needsProfile: return "Needs its profile"
            case .needsP12: return "Needs its certificate"
            case .needsPassword, .wrongPassword: return "Locked"
            default: return "Not added"
            }
        }
    }

    private var passAlert: Bool {
        guard let p = flow.problem else { return false }
        return ![.needsProfile, .needsP12, .needsPassword, .wrongPassword].contains(p.kind)
    }

    // MARK: Fields and checks

    private static var runningChecks: [PassCheck] {
        [.running("Pair"), .running("This \(Device.name)"), .running("Apple", "Asking"), .running("Expiry")]
    }

    private static func finalChecks(_ cert: Certificate) -> [PassCheck] {
        [
            .passed("Pair", "Matches"),
            cert.includesThisDevice == true ? .passed("This \(Device.name)", "Included") : .unknown("This \(Device.name)"),
            cert.revoked == false ? .passed("Apple", "Valid") : .unknown("Apple"),
            .passed("Expiry", "\(Fmt.days(until: cert.expires)) days"),
        ]
    }

    /// The four checks, or nil when the pass shows its file fields instead.
    private var checks: [PassCheck]? {
        switch flow.phase {
        case .checking:
            return Self.runningChecks
        case .minted(let cert, _):
            let final = Self.finalChecks(cert)
            let running = Self.runningChecks
            return (0..<4).map { $0 < mint.resolved ? final[$0] : running[$0] }
        case .problem(let p):
            switch p.kind {
            case .deviceNotIncluded:
                return [.passed("Pair", "Matches"), .failed("This \(Device.name)", "Missing"), .skipped("Apple"), .skipped("Expiry")]
            case .revoked:
                return [.passed("Pair", "Matches"), .skipped("This \(Device.name)"), .failed("Apple", "Revoked"), .skipped("Expiry")]
            case .certificateExpired, .profileExpired:
                return [.passed("Pair", "Matches"), .skipped("This \(Device.name)"), .skipped("Apple"), .failed("Expiry", "Ended")]
            case .notYetValid:
                return [.passed("Pair", "Matches"), .skipped("This \(Device.name)"), .skipped("Apple"), .failed("Expiry", "Not yet")]
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private var fields: [PassField] {
        let found = flow.found
        let p12Name = found.p12.map(shortName) ?? flow.files.first(where: \.isIdentity)?.name
        let profileName = found.profile.map(shortName) ?? flow.files.first(where: \.isProfile)?.name
        let pick = { picking = true }
        func empty(_ label: String) -> PassField {
            PassField(label: label, value: label == "Certificate" ? ".p12" : ".mobileprovision", mark: .add, action: pick)
        }
        func wanted(_ label: String) -> PassField {
            PassField(label: label, value: "Add", mark: .add, wanted: true, action: pick)
        }
        func has(_ label: String, _ name: String?) -> PassField {
            name.map { PassField(label: label, value: $0, mark: .done) } ?? empty(label)
        }
        func bad(_ label: String, _ name: String?) -> PassField {
            PassField(label: label, value: name ?? "Doesn't work", mark: .failed)
        }
        guard let problem = flow.problem else { return [empty("Certificate"), empty("Profile")] }
        switch problem.kind {
        case .needsProfile: return [has("Certificate", p12Name), wanted("Profile")]
        case .needsP12: return [wanted("Certificate"), has("Profile", profileName)]
        case .needsPassword, .wrongPassword:
            return [PassField(label: "Certificate", value: "Locked", mark: .locked), has("Profile", profileName)]
        case .mismatch, .appStoreProfile, .wrongPlatform, .profileNotFromApple, .damagedProfile:
            return [has("Certificate", p12Name),
                    bad("Profile", (problem.file ?? found.profile).map(shortName) ?? profileName)]
        case .certificateWithoutKey, .damagedP12, .unsupportedP12:
            return [bad("Certificate", (problem.file ?? found.p12).map(shortName)), has("Profile", profileName)]
        default:
            return [empty("Certificate"), empty("Profile")]
        }
    }

    /// "dist/cert.p12" reads as just the file on a pass field.
    private func shortName(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    // MARK: Choose

    /// The candidate in front of the deck.
    private func front(of candidates: [CertificateCandidate]) -> CertificateCandidate {
        candidates.first { $0.id == flow.selected } ?? candidates[0]
    }

    @ViewBuilder private func chooseDeck(_ candidates: [CertificateCandidate]) -> some View {
        let front = self.front(of: candidates)
        let others = candidates.filter { $0.id != front.id }
        VStack(alignment: .leading, spacing: 0) {
            Text("\(CountWord.of(candidates.count)) in \(flow.hasZip ? "this ZIP" : "these files")")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: -24) {
                ForEach(Array(others.enumerated()), id: \.element.id) { i, c in
                    Button {
                        withAnimation(Theme.smooth) { flow.selected = c.id }
                    } label: { CandidateStrip(candidate: c) }
                        .buttonStyle(PressScale())
                        .disabled(c.blocker != nil)
                        .zIndex(Double(i))
                }
                CertificatePass(certificate: front.passCertificate, detail: front.kind.pickReason)
                    .zIndex(Double(others.count))
                    .accessibilityAddTraits(.isSelected)
                    .id(front.id)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }
            .padding(.top, 16)
            Text(chooseCaption(candidates, front: front))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
    }

    private func chooseCaption(_ candidates: [CertificateCandidate], front: CertificateCandidate) -> String {
        let best = candidates.first(where: \.recommended) ?? candidates[0]
        let other = candidates.first { $0.id != front.id }
        let otherName = other.map { $0.kind == front.kind ? "the other one" : $0.kind.title } ?? "another"
        guard front.id == best.id else { return "\(best.kind.title) is the better fit. Tap it to switch back." }
        var why: [String] = []
        if best.includesThisDevice == true { why.append("includes this \(Device.name)") }
        if candidates.allSatisfy({ $0.expires <= best.expires }) { why.append("lasts longest") }
        let lead = why.isEmpty ? "\(best.kind.title) is the better fit."
            : "\(best.kind.title) \(why.reversed().joined(separator: " and "))."
        return lead + " Tap \(otherName) to use it instead."
    }

    // MARK: Print

    /// The checks finish, then the real one spreads out from the corner.
    private func printingPass(_ cert: Certificate?) -> some View {
        ZStack {
            if !mint.done {
                blankPass.accessibilityHidden(cert != nil)
            }
            if let cert { inkedPass(cert).transition(.identity) }
        }
        .opacity(mint.handedOff ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { passFrame = $0 }
    }

    private func inkedPass(_ cert: Certificate) -> some View {
        CertificatePass(certificate: cert, printing: mint.printing)
                .mask {
                    GeometryReader { geo in inked(Circle(), in: geo.size) }
                }
                .overlay {
                    // The ink's edge: a 14 % white wave passing outwards, gone once the print is done.
                    GeometryReader { geo in
                        inked(Circle().stroke(.white.opacity(0.14), lineWidth: 18).blur(radius: 6), in: geo.size)
                            .opacity(mint.wave)
                    }
                    .clipShape(Pass.shape)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.10), .clear], startPoint: .leading,
                                       endPoint: .trailing)
                            .frame(width: geo.size.width * 0.45, height: geo.size.height * 2)
                            .rotationEffect(.degrees(18))
                            .position(x: geo.size.width * (0.5 + mint.sheen * 0.9), y: geo.size.height / 2)
                            .opacity(mint.sheenOn ? 1 : 0)
                    }
                    .clipShape(Pass.shape)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .opacity(mint.reveal)
                .accessibilityHidden(!mint.done)
    }

    /// Starts in the corner and grows until it covers everything.
    private func inked(_ circle: some View, in size: CGSize) -> some View {
        let centre = Pass.rosetteCentre(in: size)
        let radius = mint.ink * (hypot(centre.x, size.height - centre.y) + 12)
        return circle.frame(width: radius * 2, height: radius * 2).position(centre)
    }

    /// The whole animation, in ms. Ticks from 200 to 620, then they fade. The pass spreads out from 950, the text under it
    /// comes in from 1250, the days count from 1050 to 1850, and the seal lands at 1650 with a buzz.
    private func printPass(_ cert: Certificate) async {
        let days = Fmt.days(until: cert.expires)
        if reduceMotion {
            // With Reduce Motion it only fades.
            mint = MintState(resolved: 4, ink: 1, reveal: 0)
            withAnimation(.easeInOut(duration: 0.35)) {
                mint.footHidden = true
                mint.reveal = 1
                mint.fileHidden = true
                mint.copyShown = true
                mint.done = true
            }
            mint.stamps += 1
            return
        }
        mint = MintState(printing: PassPrinting(days: 0, stamped: false))
        let start = ContinuousClock.now
        func at(_ ms: Int) async {
            #if DEBUG
            if let stop = flow.lensStop, ms > stop { try? await Task.sleep(for: .seconds(3_600)) }
            #endif
            try? await Task.sleep(until: start + .milliseconds(ms), clock: .continuous)
        }

        for i in 0..<4 {
            await at(200 + i * 140)
            withAnimation(Theme.snappy) { mint.resolved = i + 1 }
        }
        await at(850)
        withAnimation(.easeOut(duration: 0.2)) {
            mint.footHidden = true
            mint.fileHidden = true
        }
        await at(950)
        mint.wave = 1
        withAnimation(.easeOut(duration: 0.7)) { mint.ink = 1 }
        var ms = 1050
        while ms <= 1850 {
            await at(ms)
            let progress = Double(ms - 1050) / 800
            let eased = 1 - pow(1 - progress, 3)
            mint.printing?.days = Int((Double(days) * eased).rounded())
            if ms >= 1250, !mint.copyShown { mint.copyShown = true }
            if ms >= 1450, mint.wave == 1 {
                withAnimation(.easeOut(duration: 0.2)) { mint.wave = 0 }
            }
            if ms >= 1650, mint.printing?.stamped == false {
                withAnimation(.bouncy(duration: 0.25, extraBounce: 0.25)) { mint.printing?.stamped = true }
                mint.stamps += 1
            }
            if ms >= 1800, !mint.sheenOn {
                mint.sheenOn = true
                withAnimation(.easeInOut(duration: 0.6)) { mint.sheen = 1 }
            }
            ms += 33
        }
        mint.printing?.days = days
        await at(2450)
        mint.printing = nil
        mint.sheenOn = false
        mint.done = true
    }

    // MARK: - Below the pass

    @ViewBuilder private var below: some View {
        switch flow.phase {
        case .empty, .choosing:
            EmptyView()
        case .checking, .minted:
            ZStack(alignment: .top) {
                // Holds the space from the start, so the sheet doesn't grow when the text comes in.
                addedCopy(head: "In your Library", line: "New installs use it from now on.", checks: Self.runningChecks,
                          notes: flow.udid == nil ? [.deviceNotChecked] : [])
                    .hidden()
                if case .minted(let cert, let report) = flow.phase { mintedCopy(cert, report) }
                fileRow
                    .opacity(mint.fileHidden ? 0 : 1)
                    .accessibilityHidden(mint.fileHidden)
            }
        case .problem(let problem):
            switch problem.kind {
            case .needsProfile: nextStep("Now add the .mobileprovision that came with it.")
            case .needsP12: nextStep("Now add the .p12 that goes with it.")
            case .needsPassword, .wrongPassword: passwordBlock(problem)
            default:
                ImportErrorLine(line: problem.title,
                                fix: [problem.message, problem.fix].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
    }

    private func nextStep(_ line: String) -> some View {
        Text(line)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The file being checked, like a Files row.
    private var fileRow: some View {
        let first = flow.files.first
        let count = flow.files.count + flow.links.count
        let symbol = first.map { $0.isFolder ? "folder.fill" : $0.isZip ? "doc.zipper" : "doc.fill" } ?? "link"
        let name = first?.name ?? (flow.links.isEmpty ? "Files" : "Certificate link")
        return HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(name)
                .font(.body)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if count > 1 {
                (Text("\(count)").font(Mono.font(.body)) + Text(flow.links.isEmpty ? " files" : " items").font(.body))
                    .foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, Theme.margin)
        .frame(minHeight: 52)
        .cardBackground()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func passwordBlock(_ problem: CertificateImportProblem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Group {
                    if showPassword {
                        TextField("Password", text: $flow.password)
                    } else {
                        SecureField("Password", text: $flow.password)
                    }
                }
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($passwordFocused)
                .submitLabel(.go)
                .onSubmit { Task { await flow.unlock() } }
                .font(.body)
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye" : "eye.slash")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
            }
            .padding(.leading, Theme.margin)
            .padding(.trailing, 4)
            .frame(minHeight: 52)
            .background(Theme.card, in: Capsule())
            .overlay {
                if flow.passwordRefused {
                    Capsule().strokeBorder(Pass.red, lineWidth: 1)
                }
            }
            if problem.kind == .wrongPassword {
                ImportErrorLine(line: problem.title, fix: problem.fix)
            } else {
                Text(problem.canSkip ? problem.message : "The password that came with the .p12.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func mintedCopy(_ cert: Certificate, _ report: CertificateImportReport) -> some View {
        let (head, line): (String, String) = switch report.outcome {
        case .added: ("In your Library", "New installs use it from now on.")
        case .alreadyAdded: ("Already in your Library", "New installs use it from now on.")
        case .profileUpdated: ("Profile updated", "Same certificate, newer profile. New installs use it from now on.")
        }
        // Which password worked doesn't matter any more, and the pass already says how long is left.
        let notes = report.notes.filter {
            switch $0.kind {
            case .passwordFound, .expiresSoon: false
            case .otherPairs: !report.alternatives.isEmpty
            default: true
            }
        }
        addedCopy(head: head, line: line, checks: Self.finalChecks(cert), notes: Array(notes.prefix(3)))
    }

    private func addedCopy(head: String, line: String, checks: [PassCheck], notes: [CertificateImportNote]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(head)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .arrives(mint.copyShown, order: 0)
            CheckRecap(checks: checks)
                .arrives(mint.copyShown, order: 1)
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(notes) { note in
                        Text(note.text)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .arrives(mint.copyShown, order: 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    @ViewBuilder private var actions: some View {
        // Paste It has room of its own, and without the 8 the empty sheet is as tall as the next ones.
        VStack(spacing: flow.phase == .empty ? 0 : 8) {
            switch flow.phase {
            case .empty:
                PrimaryButton(title: "Choose Files") { picking = true }
                pasteLine
            case .checking, .minted:
                // Cancel sits where Done will be, so nothing moves when they swap.
                ZStack {
                    PrimaryButton(title: "Done") { land() }
                        .arrives(mint.copyShown, order: 3)
                        .disabled(!mint.copyShown)
                        .accessibilityHidden(!mint.copyShown)
                    if !flow.isMinted { secondary("Cancel", quiet: true) { flow.cancel() } }
                }
            case .choosing(let candidates, _):
                let front = self.front(of: candidates)
                let sameKind = candidates.filter { $0.kind == front.kind }.count > 1
                PrimaryButton(title: sameKind ? "Use This One" : "Use \(front.kind.title)") {
                    Task { await flow.useSelected() }
                }
            case .problem(let problem):
                problemActions(problem)
            }
        }
    }

    @ViewBuilder private func problemActions(_ problem: CertificateImportProblem) -> some View {
        switch problem.kind {
        case .needsProfile, .mismatch:
            PrimaryButton(title: "Choose Profile") { picking = true }
            secondary("Start Again") { flow.startAgain() }
        case .needsP12:
            PrimaryButton(title: "Choose Certificate") { picking = true }
            secondary("Start Again") { flow.startAgain() }
        case .needsPassword, .wrongPassword:
            PrimaryButton(title: flow.unlocking ? "Unlocking" : "Unlock",
                          enabled: !flow.password.isEmpty && !flow.unlocking) {
                Task { await flow.unlock() }
            }
            if problem.canSkip {
                secondary("Use the Other Certificate") { Task { await flow.skipLockedCertificate() } }
            }
        case .deviceNotIncluded:
            PrimaryButton(title: "Choose Other Files") { chooseAgain() }
        case .linkUnreachable, .couldNotSave:
            PrimaryButton(title: "Try Again") { Task { await flow.retry() } }
            secondary("Start Again") { flow.startAgain() }
        default:
            PrimaryButton(title: "Choose Files") { chooseAgain() }
        }
    }

    private func secondary(_ title: String, quiet: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(quiet ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Sent a link? Paste It". Only looks at the clipboard when you tap it, so iOS doesn't ask before that.
    private var pasteLine: some View {
        Button(action: paste) {
            (Text("Sent a link? ").foregroundStyle(.secondary) + Text("Paste It").fontWeight(.semibold))
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Paste It")
        .accessibilityHint("Adds a certificate link you copied")
    }

    private func paste() {
        let board = UIPasteboard.general
        var links: [URL] = []
        if board.hasURLs {
            links = (board.urls ?? []).filter { !$0.isFileURL }
        } else if board.hasStrings {
            links = CertLinks.find(in: board.string ?? "")
        }
        guard !links.isEmpty else {
            flow.show(CertificateCopy.problem(.linkInvalid, file: nil, date: nil, found: .init()))
            return
        }
        Task { await flow.add(links: links) }
    }

    private func chooseAgain() {
        flow.startAgain()
        picking = true
    }

    // MARK: - Sources

    private func start() {
        guard !started else { return }
        started = true
        model.certificateImportOpen = true
        #if DEBUG
        if let lens = model.importLens {
            model.importLens = nil
            flow = lens
            if lens.lensAutoRun { Task { await lens.retry() } }
            focusPasswordSoon()
            return
        }
        #endif
        flow.importer = { [model] request in await model.importCertificate(request) }
        let pending = initialFiles + model.incomingCertificateFiles
        model.incomingCertificateFiles = []
        if !pending.isEmpty { add(pending) }
        let links = model.incomingCertificateLinks
        model.incomingCertificateLinks = []
        if !links.isEmpty { Task { await flow.add(links: links) } }
    }

    private func focusPasswordSoon() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if flow.asksPassword { passwordFocused = true }
        }
    }

    private func add(_ urls: [URL]) {
        Task {
            let staged = await Task.detached(priority: .userInitiated) { CertStaging.stage(urls) }.value
            await flow.add(staged)
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty, !flow.isMinted else { return false }
        let target = flow
        CertStaging.stage(providers) { files in
            Task { @MainActor in await target.add(files) }
        }
        return true
    }

    // MARK: - Leaving

    /// Done: the pass leaves the sheet and lands on top of the Library stack (AppModel.land).
    private func land() {
        guard case .minted(let cert, _) = flow.phase, !landed else { return }
        landed = true
        mint.handedOff = true
        landCertificate(cert, from: passFrame)
        close()
    }

    private func landCertificate(_ cert: Certificate, from frame: CGRect?) {
        #if DEBUG
        if flow.isLens { model.landLens(cert, from: frame); return }
        #endif
        model.land(cert, from: frame)
    }

    private func close() {
        if let onDone { onDone() } else { dismiss() }
    }

    private func finish() {
        model.certificateImportOpen = false
        // Swiped away after it printed: it's still added, so it still becomes the active pass.
        if case .minted(let cert, _) = flow.phase, !landed {
            landed = true
            landCertificate(cert, from: nil)
        } else {
            flow.abandon()   // swiped away mid-check: nothing gets saved behind the user's back
        }
        #if DEBUG
        if flow.isLens { return }
        #endif
        CertStaging.clear()
    }
}

private extension View {
    /// Fades in and moves up a bit, one after the other.
    func arrives(_ shown: Bool, order: Int) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
            .animation(Theme.smooth.delay(Double(order) * 0.07), value: shown)
    }
}

/// The print's moving parts.
private struct MintState: Equatable {
    var resolved = 0
    var footHidden = false
    var ink: CGFloat = 0
    var reveal: Double = 1
    var wave: Double = 0
    var printing: PassPrinting?
    var sheen: CGFloat = -1
    var sheenOn = false
    var fileHidden = false
    var copyShown = false
    var stamps = 0
    var done = false
    var handedOff = false
}
