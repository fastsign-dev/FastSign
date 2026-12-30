import SwiftUI

/// Settings: how it looks, updates, and who made what.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Look") {
                    segmented("Appearance", Preferences.Appearance.allCases, \.appearance, title: \.title)
                    segmented("Install screen", Preferences.InstallStyle.allCases, \.installStyle, title: \.title)
                    if OfficialFeed.isIncluded {
                        segmented("Start page", DiscoverSide.allCases, \.startPage, title: \.title)
                            .onChange(of: model.prefs.startPage) { _, page in
                                UserDefaults.standard.set(page.rawValue, forKey: DiscoverSide.storageKey)
                            }
                    }
                }
                Section("App page icon") {
                    HeroStylePicker(selection: model.prefs.heroStyle) { style in model.updatePrefs { $0.heroStyle = style } }
                        .listRowInsets(EdgeInsets(top: 12, leading: 10, bottom: 12, trailing: 10))
                }
                Section("Accent") {
                    AccentPicker(selection: model.prefs.accent) { accent in model.updatePrefs { $0.accent = accent } }
                        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                }
                Section("Library") {
                    Toggle(isOn: Binding(get: { model.prefs.showsApps }, set: { on in model.updatePrefs { $0.showsApps = on } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show your apps")
                            Text("Off puts them behind one line you can tap.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(.green)
                    .padding(.vertical, 4)
                }
                Section("Signing") { FasterSigningToggle().padding(.vertical, 4) }
                if model.offersDNS { DNSSection() }
                if model.selfUpdate.state != .unconfigured { updateSection }
                Section("Storage") { ClearAppFiles() }
                Section {
                    DiscordLink()
                    InstallLogMenu()
                } footer: {
                    Text("An install log includes the app's name, your iOS version and the install steps. No passwords or certificate files. Nothing is sent.")
                }
                Section {
                    NavigationLink("About FastSign") { AboutView() }
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }
            }
            .listSectionSpacing(Theme.groupGap)
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(.secondary)
            // A sheet that's already open doesn't notice when you switch to dark mode. So build it again.
            .id(model.prefs.appearance)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
            }
        }
        .tint(.primary)
        .preferredColorScheme(model.prefs.appearance.scheme)
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
        // Always a fresh look: Later and Skip This Version only quiet the launch alert.
        .task { await model.selfUpdate.refresh() }
        .alert(model.selfUpdate.blocked?.title ?? "", isPresented: Binding(get: { model.selfUpdate.blocked != nil },
                                                                         set: { if !$0 { model.selfUpdate.blocked = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.selfUpdate.blocked?.reason ?? "")
        }
        .alert("Update from the website", isPresented: Binding(get: { model.selfUpdate.byBrowser },
                                                               set: { model.selfUpdate.byBrowser = $0 })) {
            Button("Open Website") { UIApplication.shared.open(SelfUpdateLive.websiteURL) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SelfUpdate.browserSteps(iOSMajor: SelfUpdateLive.iOSMajor))
        }
    }

    private struct FasterSigningToggle: View {
        @AppStorage(BurrowSigner.defaultsKey) private var on = true

        var body: some View {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Faster signing")
                    Text("Apps it can't handle are signed the usual way.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The app's tint would make an on switch a white pill with a white knob.
            .tint(.green)
            .onChange(of: on) { _, on in if !on { BurrowDesk.shared.clear() } }
        }
    }

    /// A titled segmented control bound to one preference.
    private func segmented<Value: Hashable>(_ label: String, _ values: [Value], _ key: WritableKeyPath<Preferences, Value>,
                                            title: KeyPath<Value, String>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
            Picker(label, selection: Binding(get: { model.prefs[keyPath: key] },
                                             set: { v in model.updatePrefs { $0[keyPath: key] = v } })) {
                ForEach(values, id: \.self) { Text($0[keyPath: title]).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(.vertical, 6)
    }

    /// Only when an update source is configured. docs/SELF-UPDATE.md has the detail.
    private var updateSection: some View {
        let update = model.selfUpdate
        let returning = if case .returnToStable = update.state { true } else { false }
        let available = if case .available = update.state { true } else { returning }
        return Section {
            Button {
                switch model.prepareSelfUpdate() {
                case .ready(let request): afterDismissing { model.start(request) }
                case .blocked(let problem): update.blocked = problem
                case .noCertificate: afterDismissing { model.showCertificateSheet = true }
                case .byBrowser: update.byBrowser = true
                case .nothing: break
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(returning ? "Return to Stable" : "Update FastSign").foregroundStyle(available ? .primary : .secondary)
                        Text(update.line).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if update.state == .checking {
                        ProgressView()
                    } else if let figure = update.figure {
                        Text(figure).font(Mono.font(.body)).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .disabled(!available)
            .accessibilityHint(!available ? "" : SelfUpdateLive.updatesItself
                ? "Signs the update with your certificate. FastSign closes to finish it." : "Shows how to update from the website.")
            if SelfUpdateLive.updatesItself { BetaToggle().padding(.vertical, 4) }
        } footer: {
            Text(SelfUpdateLive.updatesItself
                ? "FastSign signs the update on this \(Device.name) with your certificate, then closes to finish it. Your certificates and apps stay."
                : "On this version of iOS, FastSign is updated from its website. Your certificates and apps stay.")
        }
    }

    /// Close this first, then do it. Wait until it's really gone: the install screen loses its words if it opens while
    /// this is still closing.
    private func afterDismissing(_ action: @escaping @MainActor () -> Void) {
        model.afterSettings = action
        dismiss()
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(version).font(Mono.font(.body)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Link(destination: URL(string: "https://fastsign.dev")!) {
                    HStack {
                        Text("fastsign.dev").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            } footer: {
                Text("Apps are signed on this \(Device.name). Your certificate never leaves it. A new build of FastSign keeps your certificates and apps when it has the same bundle ID and team as this one.")
            }
        }
        .listSectionSpacing(Theme.groupGap)
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var version: String {
        SelfUpdateLive.runningVersion.description
    }
}

/// Everything FastSign keeps that you can get again, gone in one go.
private struct ClearAppFiles: View {
    @Environment(AppModel.self) private var model
    @ViewState private var size: Int64?
    @ViewState private var asking = false
    @ViewState private var clearing = false

    /// An empty icon cache still takes up a little.
    private var nothing: Bool { (size ?? 0) < 1_000_000 }

    var body: some View {
        Button { asking = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clear app files").foregroundStyle(nothing || model.isBusy ? .secondary : .primary)
                    Text("Apps you imported, downloads and icons.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if clearing || size == nil {
                    ProgressView()
                } else {
                    Text(nothing ? "Empty" : Fmt.size(size)).font(nothing ? .body : Mono.font(.body)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .disabled(nothing || clearing || model.isBusy)
        .task { size = await model.clearableSize() }
        .confirmationDialog("Clear app files?", isPresented: $asking, titleVisibility: .visible) {
            Button("Clear \(Fmt.size(size))", role: .destructive) {
                clearing = true
                Task {
                    await model.clearAppFiles()
                    size = await model.clearableSize()
                    clearing = false
                }
            }
        } message: {
            Text("Your certificates, settings and installed apps stay."
                + (model.needsImportedFiles ? " To reinstall an app you imported, you'll need its file again." : ""))
        }
    }
}

/// The last few installs, to copy and send to someone.
private struct InstallLogMenu: View {
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var attempts: [InstallAttempt] = []
    @ViewState private var copied = false

    var body: some View {
        Menu {
            ForEach(attempts) { attempt in
                Button {
                    UIPasteboard.general.string = AttemptLog.report(attempt)
                    copied = true
                } label: {
                    // A menu shows the second Text as a smaller line under the first.
                    Text(attempt.name.isEmpty ? "App" : attempt.name)
                    Text(AttemptReport.when(attempt))
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Copy install log").foregroundStyle(attempts.isEmpty ? .secondary : .primary)
                    if attempts.isEmpty || copied {
                        Text(copied ? "Copied. Paste it in Discord." : "Nothing installed yet")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .disabled(attempts.isEmpty)
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        // Coming back to FastSign can change how an install ended (it landed while away).
        .task(id: scenePhase) { if scenePhase == .active { attempts = AttemptLog.store.all() } }
    }
}
