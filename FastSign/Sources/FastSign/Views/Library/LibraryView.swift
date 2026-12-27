import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var confirmForget: InstalledApp?
    /// Where a new certificate starts when it flies over from the sheet.
    @ViewState private var passOffset: CGFloat = 0
    @ViewState private var stackTop: CGFloat = 0
    @ViewState private var fanOpen = false

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.libraryPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PageHeader(title: "Library") {
                        HeaderCircleButton(systemImage: "gearshape", label: "Settings") { model.showSettings = true }
                    }
                    if layout.columns {
                        // iPad, wide: the pass on the left, the apps beside it.
                        HStack(alignment: .top, spacing: PageLayout.panelGap) {
                            certificate
                                .frame(width: PageLayout.leadColumn)
                                .padding(.top, 8)
                                .zIndex(1)
                            VStack(alignment: .leading, spacing: 0) { apps(margin: 0) }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .environment(\.pageLayout, PageLayout(margin: 0, width: layout.width, regular: true))
                        .padding(.horizontal, layout.margin)
                    } else {
                        certificate
                            .padding(.horizontal, layout.margin)
                            .padding(.top, 8)   // Discover's first block sits 22 under the header too
                            .padding(.bottom, Theme.groupGap)
                            .zIndex(1)          // a landing pass flies over the apps
                        apps(margin: layout.margin).followsCertificateFan(fanOpen)
                    }
                }
                .padding(.bottom, 24)
                .animation(Theme.smooth, value: model.activeCertificate)
                .animation(Theme.smooth, value: model.certificates.count)
            }
            .background(Theme.canvas)
            .navigationTitle("Library")
            // Has to be inline even though you can't see the bar. With a large title iOS stops 54 pt too early when you
            // pull, and then jumps.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .navigationDestination(for: SourceRoute.self) { SourceAppsView(sourceID: $0.id) }
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .manage: LibraryManageView()
                }
            }
            .navigationDestination(for: ListRoute.self) { list in
                switch list {
                case .trending: TrendingListView()
                case .latest: LatestListView()
                }
            }
            .onAppear { model.refreshEngine() }
            .onChange(of: model.landing) { _, landing in land(landing) }
            .sheet(isPresented: $model.showSettings, onDismiss: {
                let next = model.afterSettings
                model.afterSettings = nil
                next?()
            }) { SettingsSheet().padSheet() }
            // For iPhone and small windows. On iPad the dialog's on the row.
            .removeFromLibraryDialog($confirmForget, shows: confirmForget != nil && !layout.regular)
        }
    }

    /// There's something wrong with the certificate, so it gets the green button.
    private var certificateNeedsAction: Bool {
        guard let certificate = model.activeCertificate else { return true }
        return PassStatus(certificate).isProblem
    }

    // MARK: Certificate

    @ViewBuilder private var certificate: some View {
        if let active = model.activeCertificate {
            VStack(alignment: .leading, spacing: 16) {
                CertificateFan(open: $fanOpen, passOffset: passOffset)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { stackTop = $0 }
                if let advice = PassStatus(active).advice {
                    // Side by side; stacked once large text would squeeze the sentence.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            adviceText(advice).fixedSize()
                            Spacer(minLength: 8)
                            replaceButton
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            adviceText(advice)
                            replaceButton
                        }
                    }
                    .frame(minHeight: 44)
                    .transition(.opacity)
                    .followsCertificateFan(fanOpen)
                }
            }
        } else {
            EmptyPass { model.showCertificateSheet = true }
        }
    }

    /// The sheet goes away and the new certificate flies onto the stack. With Reduce Motion it just fades.
    private func land(_ landing: AppModel.Landing?) {
        guard let from = landing?.from, !reduceMotion, from.height > 0 else { return }
        let edges = CertificateFan.edgeCount(model.certificates.count)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { passOffset = from.minY - (stackTop + edges * CertificateFan.edgeStep) }
        withAnimation(.spring(duration: 0.65, bounce: 0.12)) { passOffset = 0 }
    }

    private func adviceText(_ advice: String) -> some View {
        Text(advice)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var replaceButton: some View {
        Button("Replace") { model.showCertificateSheet = true }
            .buttonStyle(RowButtonStyle(lime: !reinstallHoldsLime))
            .accessibilityHint("Add a new certificate")
    }

    // MARK: Apps

    /// Reinstall all has the green button, so nobody else gets one.
    private var reinstallHoldsLime: Bool {
        if let run = model.reinstallRun { return run.isActive || run.paused != nil }
        return model.reinstallOffer() != nil
    }

    /// Reinstall all if it makes sense, then what needs doing, then the rest: every app, or one line. `margin` is 0 in the
    /// right column on iPad.
    @ViewBuilder private func apps(margin: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Theme.groupGap) {
            if let run = model.reinstallRun {
                ReinstallProgressCard(run: run)
                    .padding(.horizontal, margin)
                    .transition(.opacity)
            } else if let offer = model.reinstallOffer() {
                ReinstallOfferCard(offer: offer)
                    .padding(.horizontal, margin)
                    .transition(.opacity)
            }
            if model.library.isEmpty {
                LibraryEmpty()
                    .padding(.horizontal, margin)
            } else {
                let triage = model.libraryTriage()
                if !triage.needs.isEmpty {
                    // One green button per screen.
                    let limeID = certificateNeedsAction || reinstallHoldsLime
                        ? nil : triage.needs.first { $0.isUpdateKeepingData }?.id
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader(title: "Needs you")
                        NeedsYouCard(needs: triage.needs, limeID: limeID, confirmForget: $confirmForget)
                            .padding(.horizontal, margin)
                    }
                }
                if !model.prefs.showsApps {
                    LibrarySummary(triage: triage)
                        .padding(.horizontal, margin)
                } else {
                    let rest = (triage.groups.flatMap(\.apps) + triage.gone).byName
                    if !rest.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionHeader(title: "Your apps")
                            LibraryAppList(apps: rest)
                                .padding(.horizontal, margin)
                        }
                    }
                }
            }
        }
        .animation(Theme.smooth, value: model.reinstallRun == nil)
    }
}

/// "Remove from Library?", while `shows` is true.
private struct RemoveFromLibraryDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var target: InstalledApp?
    let shows: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Remove from Library?",
                                   isPresented: Binding(get: { shows }, set: { if !$0 { target = nil } }),
                                   titleVisibility: .visible, presenting: target) { app in
            Button("Remove", role: .destructive) {
                // Wait until the dialog's gone, see CertificateFan.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    model.removeRecord(app)
                }
            }
        } message: { _ in
            Text("The app stays on your Home Screen.")
        }
    }
}

extension View {
    func removeFromLibraryDialog(_ target: Binding<InstalledApp?>, shows: Bool) -> some View {
        modifier(RemoveFromLibraryDialog(target: target, shows: shows))
    }
}
