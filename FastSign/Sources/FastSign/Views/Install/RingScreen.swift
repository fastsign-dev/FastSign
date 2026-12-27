import SwiftUI
import UIKit

/// Where everything goes. The numbers come from docs/INSTALL-SPEC.md.
struct RingMetrics {
    /// Full screen size.
    let size: CGSize
    /// Content insets: top is the toolbar row's bottom edge, bottom the home indicator.
    let insets: EdgeInsets
    /// The window's own safe area top (status bar or Dynamic Island), without the toolbar.
    let windowTop: CGFloat

    static let ring: CGFloat = 224
    static let icon: CGFloat = 152
    static let stroke: CGFloat = 6
    static let button = InstallButton.height
    static let buttonGap: CGFloat = 16
    static let margin = Theme.margin
    static let textInset: CGFloat = 32
    /// Ring, 24, title 34, 4, subtitle 22, 24, status 22.
    static let homeGroup: CGFloat = ring + 24 + 34 + 4 + 22 + 24 + 22
    /// Title, 8, status: everything under the ring while waiting.
    static let waitText: CGFloat = 24 + 34 + 8 + 22

    var contentTop: CGFloat { insets.top }
    var safeBottom: CGFloat { size.height - insets.bottom }
    /// Apple puts its alert in the middle of the safe area. I measured it, on iOS 27.
    var alertCentre: CGFloat { (windowTop + safeBottom) / 2 }
    var keepOutTop: CGFloat { alertCentre - 96 }
    var keepOutBottom: CGFloat { alertCentre + 96 }
    var buttonBottom: CGFloat { safeBottom - 8 }
    var stackTop: CGFloat { buttonBottom - 2 * Self.button - Self.buttonGap }

    var homeScale: CGFloat {
        min(1, max(0.5, (stackTop - contentTop - 32) / Self.homeGroup))
    }
    var homeCentre: CGFloat {
        let s = homeScale
        return round8((contentTop + stackTop) / 2 - Self.homeGroup * s / 2 + Self.ring * s / 2)
    }

    var waitScale: CGFloat {
        let room = keepOutTop - 16 - (contentTop + 8) - Self.waitText
        return min(0.75, max(0.5, room / Self.ring))
    }
    var waitCentre: CGFloat {
        round8(keepOutTop - 16 - Self.waitText - Self.ring * waitScale / 2)
    }

    var textWidth: CGFloat { size.width - 2 * Self.textInset }

    private func round8(_ v: CGFloat) -> CGFloat { (v / 8).rounded() * 8 }
}

// MARK: - The screen

/// The app's icon inside a progress ring.
struct RingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: InstallSession
    @Binding var showSteps: Bool
    @ViewState private var nudge = InstallNudge()

    /// Settings > Install screen. `-FSInstallStyle fullColour|ring` works too.
    private var style: Preferences.InstallStyle {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSInstallStyle"),
           let forced = Preferences.InstallStyle(rawValue: raw) {
            return forced
        }
        #endif
        return model.prefs.installStyle
    }

    /// With the app's colour everywhere, lime looks awful, so the ring and the button are white. If it fails the colour
    /// goes away and lime's fine again.
    private var fullColour: Bool { style == .fullColour }

    var body: some View {
        GeometryReader { geo in
            let ins = geo.safeAreaInsets
            let screen = CGSize(width: geo.size.width + ins.leading + ins.trailing,
                                height: geo.size.height + ins.top + ins.bottom)
            let top = WindowInsets.top
            let metrics = RingMetrics(size: screen, insets: ins, windowTop: top > 0 ? top : max(0, ins.top - 44))
            let phase = session.phase
            let waiting = phase == .waiting
            let scale = waiting ? metrics.waitScale : metrics.homeScale
            let centre = waiting ? metrics.waitCentre : metrics.homeCentre

            ZStack(alignment: .top) {
                PaletteReader(url: session.iconURL, data: session.iconPNG) { palette in
                    if fullColour {
                        ColourField(palette: palette, drained: phase == .failed)
                    } else {
                        HeroGlow(palette: palette, centre: CGPoint(x: screen.width / 2, y: centre), size: screen)
                            .opacity(phase == .failed ? 0 : 1)
                    }
                }

                hero(scale: scale, waiting: waiting, phase: phase, width: metrics.textWidth)
                    .offset(y: centre - RingMetrics.ring * scale / 2)

                if waiting, session.isFirstInstall || session.request.isSelfUpdate {
                    Text(session.request.isSelfUpdate ? InstallCopy.selfUpdate : InstallCopy.firstInstall)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: metrics.keepOutBottom + 24)
                        .transition(.opacity.animation(.easeOut(duration: 0.3).delay(0.3)))
                }

                buttons
                    .padding(.horizontal, RingMetrics.margin)
                    .frame(width: screen.width, height: screen.height - ins.bottom - 8, alignment: .bottom)
            }
            .frame(width: screen.width, height: screen.height, alignment: .top)
            .animation(.smooth(duration: 0.55), value: waiting)
            .animation(Theme.smooth, value: phase)
            .offset(x: -ins.leading, y: -ins.top)
        }
        .background(Theme.canvas.ignoresSafeArea())
        // White type on the colour field in either appearance.
        .environment(\.colorScheme, fullColour ? .dark : scheme)
        .nudging(session, $nudge)
    }

    // MARK: Hero

    private func hero(scale: CGFloat, waiting: Bool, phase: InstallPhase, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ring
                .frame(width: RingMetrics.ring, height: RingMetrics.ring)
                .scaleEffect(scale)
                .frame(width: RingMetrics.ring * scale, height: RingMetrics.ring * scale)

            Text(title(phase))
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .contentTransition(.opacity)
                .padding(.top, 24)

            if phase == .running, session.stage.isWaitingForClose {
                Text(InstallCopy.close(title(phase)))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if phase == .running, session.stage == .waitingForIOS {
                Text(InstallCopy.queued)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if !waiting, let sub = subtitle(phase) {
                Text(sub)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(phase == .running ? 3 : 6)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .padding(.top, 4)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }

            // The title already says it. The steps are still there if you tap the icon.
            if phase != .done && phase != .failed {
                statusLine
                    .padding(.top, waiting ? 8 : 24)
                    .transition(.opacity)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onTapGesture { if phase == .done || phase == .failed { showSteps = true } }
        .accessibilityAction(named: "Show steps") { showSteps = true }
    }

    private var ring: some View {
        let failed = session.phase == .failed
        return ZStack {
            HeroRing(progress: session.progress,
                     arc: failed ? Color.primary.opacity(0.28)
                         : fullColour ? Color.white : (scheme == .dark ? Theme.lime : Theme.limeText),
                     track: Color.primary.opacity(fullColour ? 0.2 : 0.1),
                     lineWidth: RingMetrics.stroke)
            AppIcon(url: session.iconURL, data: session.iconPNG, size: RingMetrics.icon)
                .saturation(failed ? 0 : 1)
                .opacity(failed ? 0.55 : 1)
                .animation(.easeOut(duration: 0.4), value: failed)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: session.isDone) { content, scale in
                    content.scaleEffect(scale)
                } keyframes: { _ in
                    SpringKeyframe(1.05, duration: 0.2, spring: .snappy)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int((session.progress * 100).rounded(.down))) percent")
    }

    private func title(_ phase: InstallPhase) -> String {
        let name = session.appName
        switch phase {
        case .done: return "\(name) is ready"
        case .failed: return session.failure?.title ?? "Something went wrong"
        default: return name
        }
    }

    private func subtitle(_ phase: InstallPhase) -> String? {
        if phase == .failed, let text = session.failureText { return text }
        // What FastSign left out (encrypted extensions) replaces the build line once the app is in.
        if phase == .done, !session.notes.isEmpty { return session.notes.joined(separator: " ") }
        return session.request.subtitle ?? session.request.version
    }

    /// The one live line. Tapping it opens the full step list.
    private var statusLine: some View {
        Button { showSteps = true } label: {
            HStack(spacing: 0) {
                Text(session.statusLabel)
                    .font(.body)
                    .foregroundStyle(.primary)
                let value = session.statusValue
                if !value.isEmpty {
                    NumberText(value)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .padding(.leading, 8)
                }
            }
            .fixedSize()
            // A new step fades in as a whole. If it's only the numbers, they roll.
            .id(session.statusLabel)
            .transition(.blurReplace)
            // The words are centred on their own. The arrow doesn't count.
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .alignmentGuide(.trailing) { d in d[.leading] - 6 }
            }
            .lineLimit(1)
            .frame(minHeight: 44)
            .padding(.horizontal, 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 22)
        .accessibilityHint("Shows every step with its time")
    }

    // MARK: Buttons

    private var buttons: some View {
        VStack(spacing: RingMetrics.buttonGap) {
            if session.phase == .running, let hint {
                footnote(hint).transition(.installButton(reduceMotion: reduceMotion))
            }
            InstallButtons(session: session, nudge: $nudge, openFill: fullColour ? .white : Theme.lime)
        }
    }

    private var hint: String? {
        if session.request.isSelfUpdate { return InstallCopy.selfUpdate }
        // Big jobs survive leaving FastSign, so say so rather than make people wait here.
        return session.mayLeaveHint ? InstallCopy.leave : nil
    }

    /// A quiet centred line where the buttons go while the install runs.
    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 16)
    }
}

// MARK: - Ring

struct HeroRing: View {
    let progress: Double
    let arc: Color
    let track: Color
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, progress)))
                .stroke(arc, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0.004 ? 1 : 0)
                .animation(Theme.smooth, value: progress)
        }
    }
}

/// The app's colour on the whole screen, darker at the bottom so you can read it. Goes grey if it fails.
private struct ColourField: View {
    let palette: IconPalette?
    let drained: Bool

    var body: some View {
        let field = (palette ?? .neutral).dominant.field(maxBrightness: 0.6)
        let top = drained ? Color(white: 0.16) : field.color
        let bottom = drained ? Color(white: 0.06) : Color(red: field.r * 0.38, green: field.g * 0.38, blue: field.b * 0.38)
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.5), value: drained)
            .animation(Theme.smooth, value: palette)
            .accessibilityHidden(true)
    }
}

/// Some of the icon's colour behind the ring. Kept dark, so the lime stands out.
private struct HeroGlow: View {
    let palette: IconPalette?
    let centre: CGPoint
    let size: CGSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colour = (palette ?? .neutral).dominant.field(maxBrightness: scheme == .dark ? 0.5 : 0.9).color
        let strength = scheme == .dark ? 1.0 : 0.35
        RadialGradient(stops: [
            .init(color: colour.opacity(0.42 * strength), location: 0),
            .init(color: colour.opacity(0.24 * strength), location: 0.3),
            .init(color: colour.opacity(0.08 * strength), location: 0.65),
            .init(color: .clear, location: 1),
        ], center: UnitPoint(x: centre.x / max(1, size.width), y: centre.y / max(1, size.height)),
           startRadius: 0, endRadius: 380)
            .frame(width: size.width, height: size.height)
            .animation(Theme.smooth, value: palette)
            .accessibilityHidden(true)
    }
}
