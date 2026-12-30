import SwiftUI
import UniformTypeIdentifiers

/// The Tweaks tab: the ones FastSign has, your own, then the ones the app came with.
struct CustomiseTweaks: View {
    @Binding var draft: CustomiseDraft
    let inside: BuildTweaks
    /// Every library the app came with. One of yours may need one of them.
    let insideFiles: [String]
    let tint: Color
    /// What it's signed with, and as.
    let certificate: Certificate?
    let bundleID: String

    @ViewState private var showFiles = false
    @ViewState private var reading = false
    @ViewState private var problem: Problem?
    @ViewState private var info: [String: TweakPackage.Info] = [:]

    private struct Problem { var file: String, message: String }
    private let inset = ConfigurePrint.inset

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if showsFilePicker {
                section("From FastSign", footer: nil) { filePickerRow }
            }
            section("Your tweaks", footer: yours.isEmpty ? nil : "Some apps close when a tweak is added. If that happens, turn it off and install the app again.") {
                ForEach(yours) { tweak in
                    row(tweak)
                    RowSeparator(leadingInset: inset)
                }
                addRow
            }
            if !inside.shown.isEmpty {
                section("Already in this app", footer: "These came with the app. FastSign can't turn them off.") {
                    ForEach(Array(inside.shown.enumerated()), id: \.element.id) { i, tweak in
                        if i > 0 { RowSeparator(leadingInset: inset) }
                        came(tweak)
                    }
                }
            }
        }
        .onAppear { for tweak in draft.options.tweaks { info[tweak.id] = TweakPackage.info(TweakPackage.folder(tweak.id)) } }
        // Any file: iPhones don't agree on what a .dylib is, and we look inside anyway.
        .filePicker(isPresented: $showFiles, types: [.data], multiple: true) { urls in Task { await add(urls) } }
        .alert("\(problem?.file ?? "That file") can't be added", isPresented: Binding(isPresent: $problem)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem?.message ?? "")
        }
    }

    private func section(_ title: String, footer: String?, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.7))
                .padding(.horizontal, inset)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows() }
                .infoSurface(RoundedRectangle(cornerRadius: ConfigurePrint.radius, style: .continuous), tint: tint, strength: 0.13)
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, inset)
            }
        }
    }

    // MARK: FastSign's

    /// Only if this certificate breaks the file picker, or it's on already.
    private var showsFilePicker: Bool {
        isOn(.filePicker) || ReadyTweak.needsFilePicker(bundleID: bundleID, applicationIdentifier: certificate?.applicationIdentifier,
                                                        team: certificate?.teamID ?? "")
    }

    private func isOn(_ tweak: ReadyTweak) -> Bool { draft.options.tweaks.contains { $0.id == tweak.id && $0.on } }

    private var filePickerRow: some View {
        Toggle(isOn: Binding(get: { isOn(.filePicker) }, set: { on in
            withAnimation(Theme.smooth) {
                draft.options.tweaks.removeAll { $0.id == ReadyTweak.filePicker.id }
                if on { draft.options.tweaks.append(ReadyTweak.filePicker.added) }
            }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Fix importing files").font(.body)
                Text("For when picking a file in the app does nothing, or there's nothing to pick.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(SwitchRow())
    }

    // MARK: Yours

    private var yours: [AddedTweak] { draft.options.tweaks.filter { !ReadyTweak.isReady($0.id) } }

    private func row(_ tweak: AddedTweak) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { tweak.on }, set: { on in
                withAnimation(Theme.smooth) { change(tweak.id) { $0.on = on } }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tweak.name).font(.body)
                    let warning = tweak.on ? warning(tweak) : nil
                    Text(warning ?? tweak.file)
                        .font(.footnote)
                        .foregroundStyle(warning == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.caution))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .modifier(SwitchRow())
            if !tweak.on {
                Button("Remove", role: .destructive) {
                    withAnimation(Theme.smooth) { draft.options.tweaks.removeAll { $0.id == tweak.id } }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.failure)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .padding(.horizontal, inset)
                .padding(.top, -8)
                .accessibilityLabel("Remove \(tweak.name)")
                .transition(.opacity)
            }
        }
    }

    private func change(_ id: String, _ edit: (inout AddedTweak) -> Void) {
        guard let i = draft.options.tweaks.firstIndex(where: { $0.id == id }) else { return }
        edit(&draft.options.tweaks[i])
    }

    /// We can't be sure about either of these, so they never stop you.
    private func warning(_ tweak: AddedTweak) -> String? {
        guard let info = info[tweak.id] else { return nil }
        let others = draft.options.tweaks.filter { $0.on && $0.id != tweak.id }.flatMap { self.info[$0.id]?.has ?? [] }
        let there = Set((others + insideFiles).map { ($0 as NSString).lastPathComponent.lowercased() })
        let missing = info.needs.filter { !there.contains($0.lowercased()) }
        if !missing.isEmpty {
            let names = missing.map { ($0 as NSString).deletingPathExtension }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
            return "Also needs \(names). Add \(missing.count == 1 ? "it" : "them") too, unless the app already has \(missing.count == 1 ? "it" : "them")."
        }
        if !info.apps.isEmpty, !info.apps.contains(where: { $0.caseInsensitiveCompare(draft.originalID) == .orderedSame }) {
            return "Made for another app, so it may do nothing here."
        }
        return nil
    }

    private var addRow: some View {
        Button { showFiles = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add from Files").font(.body).foregroundStyle(Color.primary)
                    if yours.isEmpty {
                        Text("A .dylib or a .deb.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if reading {
                    ProgressView()
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .modifier(RowFrame())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reading)
    }

    private func add(_ urls: [URL]) async {
        reading = true
        defer { reading = false }
        for url in urls {
            let id = UUID().uuidString.lowercased()
            // On the list before it's saved: if you cancel meanwhile, it still gets cleaned up.
            draft.pickedTweaks.append(id)
            let result = await Task.detached(priority: .userInitiated) { () -> Result<TweakPackage.Info, TweakPackage.Failure> in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do { return .success(try TweakPackage.save(url, to: TweakPackage.folder(id))) } catch {
                    return .failure(error as? TweakPackage.Failure ?? .couldNotSave)
                }
            }.value
            switch result {
            case .success(let found):
                info[id] = found
                let new = AddedTweak(id: id, name: found.name, file: url.lastPathComponent)
                withAnimation(Theme.smooth) {
                    // The same one again is a newer version of it.
                    if let old = draft.options.tweaks.firstIndex(where: { ($0.name, $0.file) == (new.name, new.file) || info[$0.id]?.load == found.load }) {
                        draft.options.tweaks[old] = new
                    } else {
                        draft.options.tweaks.append(new)
                    }
                }
            case .failure(let failure):
                problem = Problem(file: url.lastPathComponent, message: failure.message)
            }
        }
    }

    // MARK: The app's

    private func came(_ tweak: TweakInfo) -> some View {
        HStack(spacing: 12) {
            TweakGlyph(symbol: tweak.symbol, size: 34, tint: tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.displayName).font(.body)
                if !tweak.summary.isEmpty {
                    Text(tweak.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .modifier(RowFrame())
        .accessibilityElement(children: .combine)
    }
}
