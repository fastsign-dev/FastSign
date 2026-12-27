import SwiftUI

// The line that says how your apps are doing, for when they aren't on the page, and Reinstall all.

enum LibraryRoute: Hashable {
    case manage
}

// MARK: - Summary

/// "8 apps, all working until 15 Jul 2027", and a line for each other certificate. Opens the list.
struct LibrarySummary: View {
    @Environment(AppModel.self) private var model
    let triage: LibraryTriage

    var body: some View {
        NavigationLink(value: LibraryRoute.manage) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        line
                            .font(i == 0 ? .body : .subheadline)
                            .foregroundStyle(i == 0 ? .primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows all your apps")
    }

    /// The active certificate first, then whichever ends first.
    private var lines: [Text] {
        let activeID = model.activeCertificate?.id
        let groups = triage.groups.sorted { a, b in (a.signer.key == activeID) && (b.signer.key != activeID) }
        let gone = triage.gone.count
        let goneLine = gone == 0 ? [] : [Text("\(gone) \(Self.noun(gone)) no longer on this \(Device.name)")]
        guard !groups.isEmpty else {
            // Every app is in Needs you or deleted: the list is still worth a way in.
            return [Text("See all \(model.library.count) \(Self.noun(model.library.count))")] + goneLine
        }
        let alone = groups.count == 1 && triage.needs.isEmpty
        return groups.map { group in
            let n = group.apps.count
            // Plain SF: Mono digits and dates inside a sentence read as gappy.
            let count = Text("\(n)")
            let noun = Self.noun(n)
            guard let end = group.signer.expires else { return Text("\(count) \(noun), end date unknown") }
            let date = Text(Pass.date(end))
            if group.signer.key == activeID {
                return alone ? Text("\(count) \(noun), all working until \(date)")
                             : Text("\(count) \(noun) working until \(date)")
            }
            let holder = group.signer.holder ?? "another certificate"
            return Text("\(count) \(noun) signed by \(holder), until \(date)")
        } + goneLine
    }

    private static func noun(_ n: Int) -> String { n == 1 ? "app" : "apps" }
}

// MARK: - Reinstall all

/// Offers to reinstall everything, and says why.
struct ReinstallOfferCard: View {
    @Environment(AppModel.self) private var model
    let offer: ReinstallOffer
    @ViewState private var showsSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(offer.explanation)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                PrimaryButton(title: offer.buttonTitle) {
                    withAnimation(Theme.smooth) { model.startReinstallAll(offer) }
                }
                .accessibilityHint(hint)
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !offer.skipped.isEmpty { skipped }
            if offer.dismissable {
                Button("Not now") { withAnimation(Theme.smooth) { model.dismissReinstallOffer(offer) } }
                    .quietAction()
            }
        }
        .padding(Theme.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Theme.quietCard)
    }

    private var footnote: String {
        let switching = offer.switches ? "FastSign switches to \(offer.holder) first. " : ""
        return switching + "They install one after another, and Apple asks you to confirm each one."
    }

    private var hint: String {
        "Signs " + ReinstallOffer.apps(offer.apps.count) + " again, one after another"
    }

    /// The apps it leaves alone, each with the reason, folded away under one line.
    private var skipped: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Theme.smooth) { showsSkipped.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text("\(ReinstallOffer.apps(offer.skipped.count)) can't be redone this way")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsSkipped ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsSkipped ? "Shown" : "Hidden")
            if showsSkipped {
                ForEach(offer.skipped) { skip in
                    HStack(alignment: .top, spacing: 12) {
                        AppIcon(url: skip.app.iconURL, data: skip.app.iconPNG, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skip.app.name).font(.subheadline.weight(.semibold))
                            Text(skip.reason)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// "Reinstalling 3 of 8", with a way to stop. If it stopped early you can carry on.
struct ReinstallProgressCard: View {
    @Environment(AppModel.self) private var model
    let run: ReinstallRun

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            ProgressView(value: Double(run.doneCount), total: Double(max(run.total, 1)))
                .tint(run.isActive ? Theme.lime : Color.secondary)
                .accessibilityLabel("Reinstalled")
                .accessibilityValue("\(run.doneCount) of \(run.total)")
            actions
        }
        .padding(Theme.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Theme.quietCard)
        .animation(Theme.smooth, value: run.doneCount)
    }

    private var holder: String { Pass.holder(run.target) }
    private var skipped: Int { run.items.filter { $0.state == .skipped }.count }

    private var title: String {
        if run.finished {
            return skipped == 0 ? "All \(ReinstallOffer.apps(run.doneCount)) reinstalled with \(holder)"
                                : "\(run.doneCount) of \(run.total) reinstalled with \(holder)"
        }
        switch run.paused {
        case .failed(let name): return "\(name) didn't reinstall"
        case .stopped: return "Stopped after \(run.doneCount) of \(run.total)"
        case nil: return "Reinstalling \(run.position) of \(run.total)"
        }
    }

    private var detail: String? {
        if run.finished {
            return skipped == 0 ? nil : "\(ReinstallOffer.apps(skipped)) couldn't be fetched again."
        }
        switch run.paused {
        case .failed where run.remaining < 2: return "The install screen says why."
        case .failed where run.remaining == 2: return "The install screen says why. The other app is waiting."
        case .failed: return "The install screen says why. The other \(ReinstallOffer.apps(run.remaining - 1)) are waiting."
        case .stopped: return "\(ReinstallOffer.apps(run.remaining)) still to go."
        case nil:
            if run.stopAfterCurrent { return "Stopping once \(run.current?.app.name ?? "this one") is done." }
            return run.current.map { "\($0.app.name). Confirm with Apple when it asks." }
        }
    }

    @ViewBuilder private var actions: some View {
        if run.finished {
            Button("Done") { withAnimation(Theme.smooth) { model.closeReinstallRun() } }
                .largeGlassAction()
        } else if run.paused != nil {
            VStack(alignment: .leading, spacing: 8) {
                if run.remaining > 0 {
                    PrimaryButton(title: "Carry on with \(run.remaining) more") { model.resumeReinstallAll() }
                }
                Button("Leave the rest") { withAnimation(Theme.smooth) { model.closeReinstallRun() } }
                    .quietAction()
            }
        } else if !run.stopAfterCurrent {
            Button("Stop after this one") { model.stopReinstallAllAfterCurrent() }
                .quietAction()
        }
    }
}

// MARK: - Manage

extension [InstalledApp] {
    /// A to Z, and the newest first if two have the same name.
    var byName: [InstalledApp] {
        sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order != .orderedSame ? order == .orderedAscending : a.installedAt > b.installedAt
        }
    }
}

/// Every app you've installed. Swipe or hold to reinstall or remove one.
struct LibraryManageView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var confirmRemove: InstalledApp?

    var body: some View {
        List {
            Section {
                ForEach(model.library.byName) { app in
                    ManageRow(app: app, confirmRemove: $confirmRemove)
                        .listRowBackground(Theme.card)
                }
            } footer: {
                Text("Removing an app here leaves it on your Home Screen.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Your Apps")
        .overlay {
            if model.library.isEmpty {
                Text("Apps you get appear here.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ManageRow: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    @Binding var confirmRemove: InstalledApp?

    var body: some View {
        NavigationLink(value: AppRoute(record: app, in: model.catalogue)) {
            LibraryRowFace(app: app).padding(.vertical, 4)
        }
        .swipeActions(edge: .trailing) {
            Button("Remove", systemImage: "minus.circle") { confirmRemove = app }
                .tint(.red)
        }
        .swipeActions(edge: .leading) {
            if model.activeCanSign, model.canReinstall(app) {
                Button("Reinstall", systemImage: "arrow.clockwise") { model.reinstall(app) }
                    .tint(.gray)
                    .disabled(model.isBusy)
            }
        }
        .contextMenu { LibraryAppMenu(app: app) { confirmRemove = app } }
        .removeFromLibraryDialog($confirmRemove, shows: confirmRemove?.id == app.id)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove from Library") { confirmRemove = app }
    }
}

// MARK: - Empty

/// No apps yet: one line and the way to Discover.
struct LibraryEmpty: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apps you get appear here.")
                .font(.body)
                .foregroundStyle(.secondary)
            Button("Discover") { model.tab = .browse }
                .largeGlassAction()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    /// A plain text button with a full 44 pt target.
    func quietAction() -> some View {
        font(.body).frame(minHeight: 44).contentShape(Rectangle())
    }

    /// A card's own secondary action: a large glass capsule.
    func largeGlassAction() -> some View {
        font(.body.weight(.semibold)).controlSize(.large).glassAction()
    }
}
