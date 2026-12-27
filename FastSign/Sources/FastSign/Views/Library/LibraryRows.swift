import SwiftUI

// Your apps, right on the Library page.

/// Every app that isn't in Needs you. Swipe or hold one to reinstall or remove it.
struct LibraryAppList: View {
    let apps: [InstalledApp]
    /// Its own, so the question points at the row.
    @ViewState private var confirmForget: InstalledApp?
    /// The row that's swiped open. Only ever one.
    @ViewState private var open: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Lazy, or 60 apps all load their icon at once.
            LazyVStack(spacing: 0) {
                ForEach(apps) { app in
                    LibraryRow(app: app, last: app.id == apps.last?.id, open: $open, confirmForget: $confirmForget)
                }
            }
            .background(Theme.quietCard)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            Text("Removing an app here leaves it on your Home Screen.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.margin)
        }
        .onChange(of: apps.map(\.id)) { open = nil }
    }
}

private struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let last: Bool
    @Binding var open: String?
    @Binding var confirmForget: InstalledApp?

    var body: some View {
        let reinstalls = model.activeCanSign && model.canReinstall(app)
        SwipeRow(id: app.id, open: $open,
                 leading: reinstalls && !model.isBusy ? .init(symbol: "arrow.clockwise", tint: .gray) { model.reinstall(app) } : nil,
                 trailing: .init(symbol: "minus", tint: .red) { confirmForget = app }) {
            NavigationLink(value: AppRoute(record: app, in: model.catalogue)) {
                HStack(spacing: 8) {
                    LibraryRowFace(app: app)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, Theme.margin)
                .overlay(alignment: .bottom) {
                    if !last { RowSeparator(leadingInset: Theme.margin + LibraryRowFace.iconSize + 12) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { LibraryAppMenu(app: app) { confirmForget = app } }
        }
        .removeFromLibraryDialog($confirmForget, shows: confirmForget?.id == app.id)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove from Library") { confirmForget = app }
        .accessibilityActions {
            if reinstalls, !model.isBusy { Button("Reinstall") { model.reinstall(app) } }
        }
    }
}

/// The icon, name, version and who signed it. Here and in the list behind the one line.
struct LibraryRowFace: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let app: InstalledApp
    static let iconSize: CGFloat = 44

    var body: some View {
        let signer = model.signer(for: app)
        let here = model.isInstalled(record: app)
        HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            AppIcon(url: app.iconURL, data: app.iconPNG, size: Self.iconSize)
                .opacity(signer.state().isDead || !here ? 0.45 : 1)
                .overlay { progress }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.body.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                versionLine
                if here {
                    signerLine(signer)
                } else {
                    Text("Not on this \(Device.name)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
        }
        .frame(minHeight: 44)
    }

    /// "Taurus 21.38.2": the build line in SF, the version in Mono.
    private var versionLine: some View {
        let version = Text(app.version).font(Mono.font(.subheadline))
        let line = app.variant.flatMap { $0.isEmpty ? nil : $0 }
        return (line.map { Text("\($0) \(version)") } ?? version)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
    }

    /// "Alex Morgan, until 15 Jul 2027", or when it stopped opening.
    private func signerLine(_ signer: AppSigner) -> some View {
        let who = signer.holder ?? "Unknown certificate"
        let text: Text
        switch signer.state() {
        case .revoked: text = Text("\(who), revoked")
        case .ended(let on): text = Text("\(who), ended \(Pass.shortDate(on))")
        default:
            if let end = signer.expires {
                text = Text("\(who), until \(Pass.date(end))")
            } else {
                text = Text(who)
            }
        }
        return text
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var progress: some View {
        if let session = model.session(for: app.originalBundleID), session.isRunning {
            ZStack {
                Squircle().fill(.black.opacity(0.45))
                LiveRing(session: session, size: 22, lineWidth: 2.5)
            }
            .accessibilityHidden(true)
        }
    }
}

/// Swiping a row outside a List, which iOS can't do. One action on each side: swipe a bit to see it, or all the way to
/// do it. iOS 17 doesn't have the gesture for it, so there you hold the row.
private struct SwipeRow<Content: View>: View {
    struct Action {
        var symbol: String
        var tint: Color
        var run: () -> Void
    }

    let id: String
    @Binding var open: String?
    let leading: Action?
    let trailing: Action?
    @ViewBuilder let content: Content
    @Environment(\.layoutDirection) private var direction
    /// Towards the end of the line, so to the right in English.
    @ViewState private var offset: CGFloat = 0
    @ViewState private var start: CGFloat?
    @ViewState private var width: CGFloat = 0
    @ViewState private var crossed = false

    private let rest: CGFloat = 76
    private var far: CGFloat { max(rest * 2, width * 0.55) }

    var body: some View {
        content
            .overlay {
                // While it's open, a tap closes it.
                if open == id { Color.clear.contentShape(Rectangle()).onTapGesture { settle(nil) } }
            }
            .offset(x: offset)
            .background(alignment: .leading) { if offset > 0, let leading { button(leading) } }
            .background(alignment: .trailing) { if offset < 0, let trailing { button(trailing) } }
            .clipped()
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .modifier(RowPan(changed: pan, ended: end))
            .sensoryFeedback(.impact(weight: .light), trigger: crossed) { _, now in now }
            .onChange(of: open) { _, now in
                if now != id, offset != 0 { withAnimation(Theme.smooth) { offset = 0 } }
            }
    }

    private func button(_ action: Action) -> some View {
        Button { settle(nil); action.run() } label: {
            Capsule().fill(action.tint)
                .overlay {
                    Image(systemName: action.symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .opacity(min(1, max(0, abs(offset) / rest * 2 - 0.6)))
                }
                .frame(width: max(0, abs(offset) - 16))
                .frame(maxHeight: 52)
                .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)      // the row has these as actions
    }

    private func pan(_ dx: CGFloat) {
        let from = start ?? offset
        if start == nil { start = from; open = id }
        let wanted = from + (direction == .rightToLeft ? -dx : dx)
        // Nothing on that side: it gives a little and no more.
        offset = wanted > 0 && leading == nil || wanted < 0 && trailing == nil ? wanted / 8 : wanted
        crossed = action(at: offset) != nil && abs(offset) > far
    }

    private func end(_ dx: CGFloat, _ speed: CGFloat) {
        let speed = direction == .rightToLeft ? -speed : speed
        defer { start = nil; crossed = false }
        guard let action = action(at: offset) else { return settle(nil) }
        if abs(offset) > far {
            settle(nil)
            action.run()
        } else {
            let side: CGFloat = offset > 0 ? 1 : -1
            settle(abs(offset + speed * 0.1) > rest * 0.6 && speed * side > -300 ? side * rest : nil)
        }
    }

    private func action(at offset: CGFloat) -> Action? { offset > 0 ? leading : offset < 0 ? trailing : nil }

    private func settle(_ to: CGFloat?) {
        withAnimation(Theme.smooth) { offset = to ?? 0 }
        if to != nil { open = id } else if open == id { open = nil }
    }
}

private struct RowPan: ViewModifier {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.gesture(HorizontalPan(changed: changed, ended: ended)) } else { content }
    }
}
