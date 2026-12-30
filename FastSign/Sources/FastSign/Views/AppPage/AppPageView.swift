import SwiftUI

/// The app page: Configure, with the Customise editor in its place while editing.
struct AppPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let route: AppRoute

    @ViewState private var selectedCertificateID: CertificateIDChoice?
    @ViewState private var selectedID: String?
    @ViewState private var checks: [PreflightCheck] = []
    // Feed refreshes can change compatibility without changing a build's identifier.
    private struct CheckInputs: Equatable {
        let build: CatalogueBuild
        let localInspection: AppInspection?
        let certificate: Certificate?
        let targetID: String?
    }
    @ViewState private var checkedKey: CheckInputs?
    /// What an imported app would be signed with; a change signs it again.
    private struct SignAheadInputs: Equatable {
        let build: CatalogueBuild?
        let options: SignOptions?
        let draft: SignOptions?
        let certificate: String?
    }
    /// Customise: the page itself becomes the editor while this is set.
    @ViewState private var draft: CustomiseDraft?
    /// The certificate ID selected when Customise opened, for Cancel to put back.
    @ViewState private var certificateIDBefore: CertificateIDChoice?
    @ViewState private var pageID = UUID()

    /// An IPA opened from a file: the page reads it instead of the catalogue.
    private var imported: ImportedApp? { model.importedApp(route.local) }
    private var group: AppGroup? {
        route.local == nil ? model.catalogue.group(for: route.groupKey) : imported?.group
    }
    private var iconPNG: Data? { imported?.inspection.iconPNG }

    /// If the row had its own Get button, open exactly that build. Otherwise the newest one.
    private var build: CatalogueBuild? {
        guard let group else { return nil }
        if let id = selectedID ?? (route.exactEdition ? route.buildID : nil) {
            if let exact = group.builds.first(where: { $0.id == id }) { return exact }
            // The row might be gone after a refresh. Show something else then, not an empty page.
            if route.exactEdition { return group.rowBuild }
            return nil
        }
        if let wanted = route.buildID, let named = group.builds.first(where: { $0.id == wanted }) {
            return group.freshest(like: named)
        }
        return group.rowBuild
    }

    var body: some View {
        PaletteReader(url: group?.iconURL ?? build?.iconURL, data: iconPNG) { palette in
            page(palette)
                .background { IconGlow(palette: palette) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != nil)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if draft != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { cancelEditing() }
                }
                ToolbarItem(placement: .principal) {
                    Text("Customise").font(.headline).accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { finishEditing() }
                        .fontWeight(.semibold)
                        .disabled(!draftValid)
                }
            }
            if draft == nil, let group, let build {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(group: group, build: build)
                }
            }
        }
        .onAppear { model.openAppPages.insert(pageID) }
        .onDisappear {
            // Its button already said Installed: no bar afterwards to say it again.
            if let build, model.session(for: build.bundleID)?.isDone == true, !model.showInstallSheet { model.endedSessionClosed() }
            model.openAppPages.remove(pageID)
        }
        .task(id: route.local) {
            if let key = route.local { await model.readImport(key) }
        }
        .task(id: SignAheadInputs(build: build, options: build.map { model.rememberedOptions(for: $0.bundleID) },
                                  draft: draftValid ? draft?.signOptions() : nil, certificate: build.flatMap(signing)?.id)) {
            if let build { await model.signAhead(build, draft: draftValid ? draft?.signOptions() : nil) }
        }
        // A file that couldn't be read: back to where it was opened from, and the alert says why.
        .onChange(of: route.local.flatMap { model.imports[$0] } == .failed) { _, failed in
            if failed { dismiss() }
        }
        // On from the start when that's the copy on the iPhone.
        .onChange(of: build.flatMap(suggestion), initial: true) { _, _ in
            selectedCertificateID = build.flatMap { model.installedChoice(for: $0, options: draft?.options) }
            certificateIDBefore = selectedCertificateID
        }
        #if DEBUG
        .task(id: build?.id) { await customiseLens() }
        #endif
    }

    @ViewBuilder private func page(_ palette: IconPalette?) -> some View {
        if let group, let build {
            let key = checkInputs(build)
            Group {
                if let draft {
                    editor(draft, group: group, build: build, palette: palette)
                } else {
                    configure(group: group, build: build, palette: palette)
                }
            }
            .task(id: key) { await runChecks(key) }
        } else if route.local == nil, model.catalogue.groupsComplete {
            // The builds are there a moment before the groups. If we don't wait, the page says the app's gone.
            EmptyState(title: "Not in your sources")
                .frame(maxHeight: .infinity)
        } else {
            heroSkeleton
        }
    }

    // MARK: More menu and Customise

    private func moreMenu(group: AppGroup, build: CatalogueBuild) -> some View {
        let installed = (selectedCertificateID.map { model.certificateRecord($0.id) } ?? model.record(for: build))
            .flatMap { model.isInstalled(record: $0) ? $0 : nil }
        return Menu {
            if let installed {
                Button("Open", systemImage: "arrow.up.forward.app") { model.open(installed) }
            }
            Button("Install a Copy", systemImage: "plus.square.on.square") { startEditing(group: group, build: build, copy: true) }
            if let url = build.appURL {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if let installed { HideUpdatesButton(app: installed) }
            if model.isCustomised(build.bundleID) {
                Divider()
                Button("Reset to Original", systemImage: "arrow.uturn.backward") {
                    withAnimation(Theme.smooth) { model.resetCustomisation(build.bundleID) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuOrder(.fixed)
        .accessibilityLabel("More")
    }

    private func startEditing(group: AppGroup, build: CatalogueBuild, copy: Bool) {
        // A duplicate starts plain, whatever the original was customised with.
        var started = CustomiseDraft(originalID: build.bundleID, originalName: group.name, originalVersion: build.version,
                                     remembered: copy ? SignOptions() : model.customisation(for: build.bundleID))
        if copy { model.duplicate(&started) }
        certificateIDBefore = selectedCertificateID
        withAnimation(Theme.smooth) { draft = started }
    }

    private var draftValid: Bool {
        guard let draft else { return false }
        return model.isValid(draft)
    }

    private func cancelEditing() {
        if let draft { model.discardPicked(draft) }
        selectedCertificateID = certificateIDBefore
        closeEditor()
    }

    private func finishEditing() {
        guard let draft, draftValid else { return }
        model.commit(draft)
        closeEditor()
    }

    private func editorGet(build: CatalogueBuild) {
        guard let draft, draftValid else { return }
        if let selectedCertificateID, !draft.isCopy {
            model.commit(draft)
            model.get(build, using: selectedCertificateID)
        } else {
            model.get(build, draft: draft)
        }
        closeEditor()
    }

    private func closeEditor() {
        withAnimation(Theme.smooth) { draft = nil }
    }

    private func editor(_ current: CustomiseDraft, group: AppGroup, build: CatalogueBuild, palette: IconPalette?) -> some View {
        // Don't use Binding($draft) here. The editor is still on screen while it fades out, but the draft's already
        // gone, and that crashes.
        let binding = Binding(get: { draft ?? current }, set: { if draft != nil { draft = $0 } })
        let files = build.facts?.injected ?? []
        return CustomiseEditor(draft: binding, build: build, iconURL: group.iconURL ?? build.iconURL, iconData: iconPNG,
                               extensions: (imported?.inspection ?? build.inspection)?.extensions ?? [],
                               inside: BuildTweaks(build), insideFiles: files,
                               tint: Self.tint(palette), suggestion: suggestion(build),
                               selectedCertificateID: $selectedCertificateID,
                               attention: editorAttention(current, build: build), get: { editorGet(build: build) })
            .transition(.opacity)
    }

    #if DEBUG
    /// `-FSLens customise*`. The editor scrolls to the right place itself.
    private func customiseLens() async {
        guard let lens = model.customiseLens, draft == nil, let group, let build else { return }
        model.customiseLens = nil
        try? await Task.sleep(for: .milliseconds(700))
        let copy = lens == "customise-copy" || lens == "customise-notifs-off"
        startEditing(group: group, build: build, copy: copy)
    }
    #endif

    // MARK: Configure

    /// Configure, the page in both debug and release builds.
    private func configure(group: AppGroup, build: CatalogueBuild, palette: IconPalette?) -> some View {
        let suggestion = suggestion(build)
        let selected = suggestion == selectedCertificateID ? suggestion : nil
        let current = checkedKey == checkInputs(build)
        // Library changes are synchronous and do not require another network check.
        let latest = current ? model.withLibraryChecks(checks, bundleID: selected?.id ?? build.bundleID, certificate: signing(build)) : []
        let attention = latest.filter { $0.level == .warning || $0.level == .blocker }
        let ctx = AppPageContext(
            group: group, build: build, builds: group.allDistinctBuilds(), iconURL: group.iconURL ?? build.iconURL,
            iconPNG: iconPNG, palette: palette, about: description(group: group, build: build),
            attention: attention, checked: current,
            blocked: !current || latest.worst == .blocker, imported: imported != nil,
            customise: { startEditing(group: group, build: build, copy: false) },
            select: { picked in withAnimation(Theme.smooth) { selectedID = picked.id } })
        return ConfigurePage(ctx: ctx, suggestion: suggestion, selectedCertificateID: $selectedCertificateID)
    }

    /// What Get would sign this with: the one you've just picked, or the one from before.
    private func signing(_ build: CatalogueBuild) -> Certificate? {
        model.certificate(for: draft?.options ?? model.customisation(for: build.bundleID))
    }

    private func suggestion(_ build: CatalogueBuild) -> CertificateIDChoice? {
        model.certificateChoice(for: build, options: draft?.options)
    }

    private func checkInputs(_ build: CatalogueBuild) -> CheckInputs {
        let suggestion = suggestion(build)
        return CheckInputs(build: build, localInspection: imported?.inspection, certificate: signing(build),
                           targetID: suggestion == selectedCertificateID ? suggestion?.id : nil)
    }

    /// What the editor warns about. If you're making a copy, the installed app doesn't matter.
    private func editorAttention(_ draft: CustomiseDraft, build: CatalogueBuild) -> [PreflightCheck] {
        guard let checkedKey, checkedKey.build == build, checkedKey.certificate == signing(build) else { return [] }
        if draft.isCopy { return checks.filter { $0.level == .blocker } }
        return model.withLibraryChecks(checks, bundleID: checkInputs(build).targetID ?? build.bundleID, certificate: signing(build))
    }

    private func runChecks(_ key: CheckInputs) async {
        let build = key.build
        // With what the store knows we can check the app before downloading it. For imported ones we have the real
        // thing.
        var inspection = key.localInspection ?? build.inspection
        if let target = key.targetID { inspection?.bundleID = target }
        var result = await model.engine.preflight(inspection, sizeBytes: build.size,
                                                  minimumOS: build.minOS, bundleID: key.targetID ?? build.bundleID,
                                                  certificateID: key.certificate?.id)
        // FastSign picks its own certificate, and nobody should delete it because of the one selected here.
        if model.isOwnFile(build.downloadURL, bundleID: build.bundleID), key.targetID == nil { result.removeAll { $0.id == "app.installed" } }
        // A previous edition or certificate can finish checking after the new one.
        guard !Task.isCancelled else { return }
        withAnimation(Theme.smooth) {
            checks = result
            checkedKey = key
        }
    }

    static func tint(_ palette: IconPalette?) -> Color {
        guard let palette, palette.dominant.saturation > 0.15 else { return Color(white: 0.32) }
        return palette.dominant.field(maxBrightness: 0.8).color
    }

    /// What the app is, and the note about this build. `-FSDescFixture 1` shows the same text every time.
    private func description(group: AppGroup, build: CatalogueBuild) -> AppDescription {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FSDescFixture") {
            return AppDescription(
                about: "Get the official YouTube app on iPhones and iPads. See what the world is watching, from the hottest music videos to what's popular in gaming, fashion, beauty, news, learning and more. Subscribe to channels you love, create content of your own, share with friends and watch on any device.",
                aboutSource: "From the App Store",
                note: "YTLite 6.0.2. Adds DontEatMyContent, YouTubeNativeShare, Return YouTube Dislike and the Open in YouTube Safari extension.")
        }
        #endif
        let buildOverview = build.overview.flatMap { $0.isEmpty ? nil : $0 }
        let about = model.catalogue.about(for: group)
        let customOverview = buildOverview ?? (about?.isCustom == true ? about?.text : nil)
        return AppDescription(overview: customOverview, about: about?.text, aboutSource: about?.sourceLabel,
                              note: model.catalogue.buildNote(build))
    }

    private var heroSkeleton: some View {
        VStack(spacing: 6) {
            Squircle().fill(Theme.raised).frame(width: 112, height: 112).padding(.bottom, 10)
            Text("App name").font(.title.bold())
            Text("Build 1.0").font(.body).foregroundStyle(.secondary)
            Capsule().fill(Theme.raised).frame(height: 50)
                .padding(.horizontal, 8)
                .padding(.top, 20)
            Spacer()
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 8)
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
    }
}

/// Shows the title in the bar once you've scrolled past it. Only from iOS 18.
struct TitleOnScroll: ViewModifier {
    @Binding var show: Bool
    var threshold: CGFloat
    var animation: Animation? = .smooth(duration: 0.25)

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top > threshold
            } action: { _, past in
                if let animation {
                    withAnimation(animation) { show = past }
                } else {
                    show = past
                }
            }
        } else {
            content
        }
    }
}
