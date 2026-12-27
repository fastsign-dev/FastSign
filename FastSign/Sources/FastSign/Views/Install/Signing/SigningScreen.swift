import SwiftUI
import UIKit

/// Where everything goes. Apple's prompt is in the middle of the window, and on iPad that's not the middle of our
/// sheet, so ask the window.
struct SigningMetrics {
    let size: CGSize
    /// The toolbar row's bottom edge, and the room under the buttons.
    let top: CGFloat, bottom: CGFloat
    /// The middle of Apple's prompt, in this view.
    let prompt: CGFloat

    static let boardSide: CGFloat = 284
    /// The smallest iPhones have no room to spare.
    private var tight: Bool { size.height < 700 }
    /// How far Apple's prompt reaches from its middle: 74 usually, 96 if the title's long.
    var keepOut: CGFloat { tight ? 84 : 96 }
    var buttonGap: CGFloat { tight ? 8 : 16 }
    /// The picture reaches this far above and below the glass's middle, for a side of 1.
    private static let above: CGFloat = 0.617, below: CGFloat = 0.45

    /// Height of one line of the sentence at the standard text size.
    var line: CGFloat { size.height >= 900 ? 40 : size.height >= 780 ? 38 : 34 }
    var wordsTop: CGFloat { prompt + keepOut + 12 }
    var buttonsTop: CGFloat { bottom - 8 - 2 * InstallButton.height - buttonGap }

    /// Where the words start when there are two buttons under them.
    func restingTop(_ height: CGFloat) -> CGFloat {
        min(wordsTop, max(top + 96, buttonsTop - 20 - height))
    }

    func place(_ side: CGFloat, from a: CGFloat, to b: CGFloat) -> FieldScene.Place {
        let reach = Self.above + Self.below
        let side = max(72, min(side, size.width * 0.645, (b - a) / reach))
        // A little under the middle: the glass below the icon is lighter than the icon.
        return .init(side: side, y: a + Self.above * side + max(0, b - a - reach * side) * 0.62)
    }
    var board: FieldScene.Place { place(Self.boardSide, from: top + 8, to: wordsTop - 24) }
    var clear: FieldScene.Place { place(208, from: top + 4, to: prompt - keepOut - 10) }
    func home(above words: CGFloat) -> FieldScene.Place { place(236, from: top + 8, to: words - 32) }
}

// MARK: - The screen

/// The install screen for apps Burrow signs. Dots turn into the icon, with one sentence under it. See
/// docs/INSTALL-SPEC.md.
struct SigningScreen: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: InstallSession
    @Binding var showSteps: Bool
    @ViewState private var nudge = InstallNudge()
    /// Signing has taken long enough to say so. Most are over before the words could be read.
    @ViewState private var saysSigning = false
    @ViewState private var wordsHeight: CGFloat = 0
    @ViewState private var footnoteHeight: CGFloat = 0
    @ViewState private var opened = CACurrentMediaTime()

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let metrics = metrics(geo)
            let phase = session.phase
            let over = phase == .done || phase == .failed
            let wordsTop = over ? metrics.restingTop(wordsHeight) : metrics.wordsTop

            ZStack(alignment: .top) {
                PaletteReader(url: session.iconURL, data: session.iconPNG) { read in
                    // The page people come from has worked it out already, so the screen needn't open grey.
                    let palette = read ?? IconStore.shared.cachedPalette(url: session.iconURL, data: session.iconPNG)
                    let tint = AppPageView.tint(palette)
                    SigningWash(tint: tint, drained: phase == .failed)
                    SigningField(url: session.iconURL, data: session.iconPNG, large: session.largeIcon, palette: palette,
                                 scene: scene(metrics, wordsTop: wordsTop, tint: tint), hashed: session.hashed)
                        .frame(width: metrics.size.width, height: metrics.wordsTop + 40)
                }

                // The first pass has no width yet, and a line laid out in none would be seen fading away.
                if geo.size.width > 1 { ScrollView {
                    SigningWords(session: session, saysSigning: saysSigning, line: metrics.line, showsFoot: hasFootRoom(metrics)) { showSteps = true }
                        .padding(.horizontal, Theme.margin)
                        .background { GeometryReader { g in Color.clear.preference(key: WordsHeight.self, value: g.size.height) } }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: metrics.size.width, height: max(60, wordsRoom(metrics, from: wordsTop, over: over)))
                .offset(y: wordsTop)
                .onPreferenceChange(WordsHeight.self) { height in
                    Task { @MainActor in if abs(height - wordsHeight) > 0.5 { wordsHeight = height } }
                } }

                VStack(spacing: metrics.buttonGap) {
                    buttons
                }
                .padding(.horizontal, Theme.margin)
                .frame(maxWidth: 560)
                .frame(width: metrics.size.width, height: metrics.bottom - 8, alignment: .bottom)
            }
            .frame(width: metrics.size.width, height: metrics.size.height, alignment: .top)
            .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.1), value: wordsTop)
            .animation(Theme.smooth, value: phase)
            .offset(x: -insets.leading, y: -insets.top)
        }
        .background(Theme.canvas.ignoresSafeArea())
        // The proof arriving, felt once.
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.7), trigger: session.signed != nil) { _, now in now }
        .nudging(session, $nudge)
        .task(id: session.isSigning) {
            guard session.isSigning, !saysSigning else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { saysSigning = true }
        }
        .onChange(of: announcement) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
        #if DEBUG
        .overlay(alignment: .bottom) { FrameReadout() }
        .overlay(alignment: .top) { PromptStandIn(shown: session.phase == .waiting) }
        #endif
    }

    private func metrics(_ geo: GeometryProxy) -> SigningMetrics {
        #if DEBUG
        if let other = SigningMetrics.lens { return other }
        #endif
        let insets = geo.safeAreaInsets
        let size = CGSize(width: geo.size.width + insets.leading + insets.trailing, height: geo.size.height + insets.top + insets.bottom)
        let window = WindowInsets.window
        let bounds = window?.bounds ?? CGRect(origin: .zero, size: size), safe = window?.safeAreaInsets ?? .zero
        let middle = (safe.top + bounds.height - safe.bottom) / 2
        return SigningMetrics(size: size, top: insets.top, bottom: size.height - insets.bottom,
                              prompt: middle - (geo.frame(in: .global).minY - insets.top))
    }

    /// The text can use everything that's free, and scrolls if that's not enough.
    private func wordsRoom(_ m: SigningMetrics, from top: CGFloat, over: Bool) -> CGFloat {
        if over { return m.buttonsTop - 12 - top }
        if nudge.promptAgain, nudge.stuck { return m.buttonsTop - 4 - top }
        let under = nudge.promptAgain || nudge.stuck ? InstallButton.height : footnote != nil ? max(InstallButton.height, footnoteHeight + 8) : 0
        return m.bottom - 8 - top - under
    }

    /// If there are two buttons, the line at the bottom only explains the first one.
    private func hasFootRoom(_ m: SigningMetrics) -> Bool {
        !(session.phase == .waiting && nudge.promptAgain && nudge.stuck) || m.wordsTop + 3 * m.line + 50 < m.buttonsTop
    }

    // MARK: The picture

    private func scene(_ m: SigningMetrics, wordsTop: CGFloat, tint: Color) -> FieldScene {
        var s = FieldScene()
        let failed = session.phase == .failed
        let stage = failed ? session.lastRunningStage : session.stage
        s.place = m.board
        s.light = scheme == .light
        s.failed = failed
        s.still = reduceMotion
        s.landed = session.isDone
        if let c = UIColor(tint).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, c.count >= 3 {
            s.tint = SIMD3(Float(c[0]), Float(c[1]), Float(c[2]))
        }
        switch stage {
        case .queued: s.filled = session.isSigning ? 1 : 0
        case .downloading(let received, let total): s.filled = total.map { $0 > 0 ? min(1, Double(received) / Double($0)) : 0 } ?? 0
        default: s.filled = 1
        }
        switch stage {
        case .openingPrompt: s.next = m.clear
        case .waitingForApproval: s.next = m.clear; s.hurry = true
        case .installing(let share), .waitingForClose(let share):
            s.next = m.home(above: wordsTop); s.hurry = true; s.installed = share ?? 0
        case .waitingForIOS: s.next = m.home(above: wordsTop); s.hurry = true; s.installed = 0
        default: break
        }
        if session.phase == .done || failed { s.next = m.home(above: wordsTop); s.hurry = true }

        let handedOver = switch stage {
        case .installing, .waitingForIOS, .waitingForClose, .done: true
        default: false
        }
        s.opens = opened + 0.45
        s.missed = session.signed.map { $0.at < opened } ?? handedOver
        if session.signed != nil || handedOver { s.wave = .over }
        else if failed || !session.isSigning { s.wave = .resting }
        else if session.isClassic {
            // About how long each of its steps takes, from what they took on a few apps.
            let pace = Double(session.request.sizeBytes ?? session.downloadTotal ?? 100_000_000) / 1_000_000 * 0.04
            switch stage {
            case .signing(let share): s.wave = .classic(from: 0.3 + 0.25 * (share ?? 0), to: 0.7, seconds: pace)
            case .verifying: s.wave = .classic(from: 0.7, to: 0.98, seconds: pace)
            default: s.wave = .classic(from: 0.04, to: 0.3, seconds: pace)
            }
        } else { s.wave = .burrow }
        #if DEBUG
        s.frozen = session.frozenWave
        #endif
        return s
    }

    // MARK: Under the words

    /// Said once each, instead of reading every number as it changes.
    private var announcement: String? {
        switch session.phase {
        case .done: return "\(session.appName) is ready"
        case .failed: return [session.failure?.title, session.failureText].compactMap { $0 }.joined(separator: ". ")
        default: break
        }
        if session.stage.isWaitingForClose { return InstallCopy.close(session.appName) }
        if let signed = session.signed { return SigningCopy.files(signed.files) + " " + SigningCopy.time(signed.seconds) }
        return nil
    }

    private var footnote: String? {
        switch session.phase {
        case .waiting:
            // Both buttons leave no room for it between them and the sentence.
            if session.request.isSelfUpdate { return nudge.promptAgain && nudge.stuck ? nil : InstallCopy.selfUpdate }
            return session.isFirstInstall && !nudge.promptAgain && !nudge.stuck ? InstallCopy.firstInstall : nil
        case .running:
            if session.request.isSelfUpdate { return InstallCopy.selfUpdate }
            // Big jobs survive leaving FastSign, so say so rather than make people wait here.
            return session.mayLeaveHint && !nudge.stuck ? InstallCopy.leave : nil
        default: return nil
        }
    }

    @ViewBuilder private var buttons: some View {
        if let footnote {
            Text(footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                // It shares what's under Apple's prompt with the sentence, so it can't take all of it.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .frame(maxWidth: 320, minHeight: 44)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footnoteHeight = $0 }
                .id(footnote)
                .transition(.installButton(reduceMotion: reduceMotion))
        }
        InstallButtons(session: session, nudge: $nudge)
    }
}

private struct WordsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The app's colour at the top, gone before the text starts. Goes away if it fails.
private struct SigningWash: View {
    let tint: Color
    let drained: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .top) {
            wash(tint).opacity(drained ? 0 : 1)
            wash(Color(white: 0.5), strength: 0.5).opacity(drained ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.5), value: drained)
        .animation(Theme.smooth, value: tint)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func wash(_ tint: Color, strength: Double = 1) -> some View {
        let dark = scheme == .dark
        let colour = dark ? tint : SigningWash.pale(tint)
        return ZStack(alignment: .top) {
            LinearGradient(stops: [
                .init(color: colour.opacity((dark ? 0.29 : 0.38) * strength), location: 0),
                .init(color: colour.opacity((dark ? 0.17 : 0.26) * strength), location: 0.42),
                .init(color: colour.opacity((dark ? 0.055 : 0.08) * strength), location: 0.7),
                .init(color: colour.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(height: 640)
            RadialGradient(stops: [
                .init(color: colour.opacity((dark ? 0.46 : 0.34) * strength), location: 0),
                .init(color: colour.opacity((dark ? 0.29 : 0.2) * strength), location: 0.4),
                .init(color: colour.opacity((dark ? 0.09 : 0.07) * strength), location: 0.75),
                .init(color: colour.opacity(0), location: 1),
            ], center: .center, startRadius: 0, endRadius: 390)
                .frame(width: 780, height: 780)
                .offset(y: -330)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    /// The same hue, bright and light enough to lie on white.
    private static func pale(_ tint: Color) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(tint).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: s * 0.55, brightness: max(b, 0.94))
    }
}

#if DEBUG
extension SigningMetrics {
    /// `-FSSize 375,667,20,0` shows what it looks like on another phone (width, height, top, bottom).
    static var lens: SigningMetrics? {
        guard let parts = UserDefaults.standard.string(forKey: "FSSize")?.split(separator: ",").compactMap({ Double($0) }), parts.count == 4 else { return nil }
        return SigningMetrics(size: CGSize(width: parts[0], height: parts[1]), top: parts[2] + 54, bottom: parts[1] - parts[3], prompt: (parts[2] + parts[1] - parts[3]) / 2)
    }
}

/// `-FSPrompt YES`: where Apple's prompt would be, for frozen states.
private struct PromptStandIn: View {
    let shown: Bool
    var body: some View {
        if shown, UserDefaults.standard.bool(forKey: "FSPrompt") {
            GeometryReader { geo in
                let other = SigningMetrics.lens
                RoundedRectangle(cornerRadius: 36, style: .continuous)
                    .fill(.regularMaterial)
                    .frame(width: 300, height: 148)
                    .position(x: (other?.size.width ?? geo.size.width) / 2, y: other?.prompt ?? geo.size.height / 2)
            }
            .ignoresSafeArea(edges: SigningMetrics.lens == nil ? [] : .all)
        }
    }
}

/// `-FSFrames YES`: how the last wave really ran, over the bottom of the screen.
private struct FrameReadout: View {
    var body: some View {
        if UserDefaults.standard.bool(forKey: "FSFrames") {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(FieldLog.text).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            .allowsHitTesting(false)
        }
    }
}
#endif
