import SwiftUI

/// "Needs you": the apps that need something, why, and one button. All the others are just one line.
struct NeedsYouCard: View {
    let needs: [LibraryTriage.Need]
    /// The one that gets the green button. Only one per screen.
    let limeID: String?
    @Binding var confirmForget: InstalledApp?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(needs.enumerated()), id: \.element.id) { i, need in
                NeedRow(need: need, lime: need.id == limeID, last: i == needs.count - 1, confirmForget: $confirmForget)
            }
        }
        .padding(.horizontal, Theme.margin)
        .cardBackground(Theme.quietCard)
    }
}

private struct NeedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let need: LibraryTriage.Need
    let lime: Bool
    let last: Bool
    @Binding var confirmForget: InstalledApp?

    private var app: InstalledApp { need.app }
    private var dead: Bool { need.kind == .revoked || need.kind == .ended }
    private var buildID: String? {
        if case .update(let build, _) = need.action { return build.id }
        return nil
    }

    var body: some View {
        NavigationLink(value: AppRoute(record: app, in: model.catalogue, buildID: buildID)) {
            HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                AppIcon(url: app.iconURL, data: app.iconPNG, size: 48)
                    .opacity(dead ? 0.45 : 1)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        words
                        if typeSize.isAccessibilitySize { action }
                    }
                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                        action
                    }
                }
                .padding(.vertical, 12)
                .frame(minHeight: 72)
                .overlay(alignment: .bottom) {
                    if !last { RowSeparator() }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { LibraryAppMenu(app: app) { confirmForget = app } }
        .modifier(TileRemoveDialog(app: app, confirmForget: $confirmForget))
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(app.name)
                .font(.body.weight(.semibold))
                .lineLimit(1)
            Text(need.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.name). \(need.reason).")
    }

    @ViewBuilder private var action: some View {
        if let session = model.session(for: app.originalBundleID), session.isRunning {
            Button { model.showInstallSheet = true } label: {
                LiveRing(session: session).frame(width: 74, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Installing \(app.name)")
        } else {
            switch need.action {
            case .update(let build, _):
                Button("Update") { model.update(app, to: build) }
                    .buttonStyle(RowButtonStyle(lime: lime && !need.clearsData))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isBusy)
                    .accessibilityLabel("Update \(app.name)")
            case .reinstall:
                Button("Reinstall") { model.reinstall(app) }
                    .buttonStyle(RowButtonStyle(lime: false))   // never lime: it may need a delete first (clearsData)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isBusy)
                    .accessibilityLabel("Reinstall \(app.name)")
                    .accessibilityHint("Signs it again with \(model.certificate(for: app).map(Pass.holder) ?? "the active certificate")")
            case nil:
                EmptyView()
            }
        }
    }
}

/// The long-press menu on any Library app, reusing the existing actions.
struct LibraryAppMenu: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let remove: () -> Void

    var body: some View {
        Button("Open", systemImage: "arrow.up.forward.app") { model.open(app) }
        if model.canSign(app), model.canReinstall(app) {
            Button("Reinstall", systemImage: "arrow.clockwise") { model.reinstall(app) }
                .disabled(model.isBusy)
        }
        HideUpdatesButton(app: app)
        if model.catalogue.group(for: app) != nil {
            Button("Show in Discover", systemImage: "square.grid.2x2") { model.showInBrowse(app) }
        }
        Divider()
        Button("Remove from Library", systemImage: "minus.circle", role: .destructive, action: remove)
    }
}

/// On iPad the dialog points at the row. On iPhone the page shows it.
private struct TileRemoveDialog: ViewModifier {
    @Environment(\.pageLayout) private var layout
    let app: InstalledApp
    @Binding var confirmForget: InstalledApp?

    func body(content: Content) -> some View {
        content.removeFromLibraryDialog($confirmForget, shows: layout.regular && confirmForget?.id == app.id)
    }
}

/// For when you hold an app in Library, and in the menu on its page. Only there with an update to hide, or a hidden one.
struct HideUpdatesButton: View {
    let app: InstalledApp
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.hidesUpdates(app) {
            Button("Show Updates", systemImage: "bell") { withAnimation(Theme.smooth) { model.hideUpdates(app, false) } }
        } else if model.update(for: app) != nil {
            Button("Hide Updates", systemImage: "bell.slash") { withAnimation(Theme.smooth) { model.hideUpdates(app, true) } }
        }
    }
}
