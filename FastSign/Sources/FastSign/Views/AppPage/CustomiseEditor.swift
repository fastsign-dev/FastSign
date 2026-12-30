import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Customise. The app page turns into this. Basics is what most people come for: the icon, the name, the bundle ID and
/// Duplicate. Then Tweaks, and the rest is in Settings. Get stays where it was.
struct CustomiseEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.tintedCard) private var card
    @Binding var draft: CustomiseDraft
    let build: CatalogueBuild
    let iconURL: URL?
    /// An imported app's own icon, read from its IPA (no URL to load).
    var iconData: Data? = nil
    let extensions: [String]
    /// The tweaks the app came with, and every library.
    let inside: BuildTweaks
    let insideFiles: [String]
    let tint: Color
    /// The certificate ID the app page would offer for this build, nil when it wouldn't.
    let suggestion: CertificateIDChoice?
    /// The app page's own choice. A copy has its own bundle ID, so this waits.
    @Binding var selectedCertificateID: CertificateIDChoice?
    /// The page's checks of this app and certificate: a blocker stops Get here too.
    let attention: [PreflightCheck]
    /// Get / Get a Copy: the page commits the draft and starts the install.
    let get: () -> Void

    @ViewState private var tab: Tab = .basics
    @ViewState private var showPhotos = false
    @ViewState private var showFiles = false
    @ViewState private var photo: PhotosPickerItem?
    @ViewState private var iconError = false
    @ViewState private var block: NotificationBlock?
    @ViewState private var barHeight: CGFloat = 0
    @FocusState private var focus: Field?

    enum Field: Hashable { case name, bundleID, version }
    enum Tab: String, CaseIterable {
        case basics = "Basics", tweaks = "Tweaks", settings = "Settings"
    }

    private let inset = ConfigurePrint.inset
    private var idProblem: CustomiseDraft.BundleIDProblem? { model.bundleIDProblem(draft) }
    private var versionInvalid: Bool { !draft.versionOK }
    /// Not while it's being typed: clearing the box is how a new name starts.
    private var nameMissing: Bool { draft.name.trimmed.isEmpty && focus != .name }
    /// One readable column on iPad, Get included.
    private var column: CGFloat { layout.regular ? 520 : .infinity }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch tab {
                case .basics:
                    icon
                    nameBox
                        .padding(.top, 22)
                    bundleIDBox
                        .padding(.top, 16)
                    duplicate
                        .padding(.top, 16)
                case .tweaks:
                    CustomiseTweaks(draft: $draft, inside: inside, insideFiles: insideFiles, tint: tint,
                                    certificate: model.certificate(for: draft.options),
                                    bundleID: certificateID?.id ?? (draft.isCopy ? draft.bundleID.trimmed : draft.originalID))
                case .settings:
                    settings
                    extensionsSection
                }
            }
            .padding(.top, 14)
            .frame(maxWidth: column)
            .padding(.horizontal, layout.margin + 4)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .id(tab)      // each one starts at its top
        .onChange(of: focus) { old, _ in
            if old == .bundleID { model.settle(&draft) }
        }
        .scrollIndicators(.never)
        .scrollDismissesKeyboard(.interactively)
        #if DEBUG
        .defaultScrollAnchor(lensAnchor)
        .onAppear { if let lensTab { tab = lensTab } }
        #endif
        .safeAreaPadding(.bottom, barHeight)
        .mask { FadeUnderBar() }
        .background(alignment: .top) { ConfigureHeroGlow(tint: tint) }
        .overlay {
            // The keyboard covers the bar rather than lifting it over the box being typed in.
            getBar
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        // Outside the mask, or it would fade with the page.
        .safeAreaInset(edge: .top, spacing: 0) { tabs }
        .toolbarBackground(.hidden, for: .navigationBar)
        .modifier(NoTopEdgeEffect())
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await useIcon { try await item.loadTransferable(type: Data.self) } }
        }
        .filePicker(isPresented: $showFiles, types: [.image]) { urls in
            guard let url = urls.first else { return }
            Task {
                await useIcon {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }
            }
        }
        .alert("That image can't be used", isPresented: $iconError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Choose a photo or an image file, such as a PNG or JPEG.")
        }
        .alert(block?.title ?? "", isPresented: Binding(isPresent: $block)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(block?.message ?? "")
        }
    }

    #if DEBUG
    /// Where to start for screenshots.
    private var lensAnchor: UnitPoint? {
        switch UserDefaults.standard.string(forKey: "FSLens") {
        case "customise-more": .bottom
        default: nil
        }
    }

    private var lensTab: Tab? {
        switch UserDefaults.standard.string(forKey: "FSLens") {
        case "customise-more", "customise-notifs-off", "customise-settings": .settings
        case "customise-tweaks": .tweaks
        default: nil
        }
    }
    #endif

    // MARK: Tabs

    private var tabs: some View {
        Picker("Customise", selection: Binding(get: { tab }, set: { picked in
            focus = nil
            tab = picked
        })) {
            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .frame(maxWidth: column)
        .padding(.horizontal, layout.margin + 4)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }

    /// Get is off because of something you can't see from here.
    private var problemElsewhere: Tab? {
        let place: Tab? = nameMissing || idProblem != nil ? .basics : versionInvalid ? .settings : nil
        return place == tab ? nil : place
    }

    // MARK: Icon

    private var icon: some View {
        VStack(spacing: 10) {
            HomePreview(url: draft.iconID == nil ? iconURL : nil, data: AppModel.iconPreview(draft.iconID) ?? iconData,
                        name: draft.name, saving: draft.savingIcon,
                        original: draft.isCopy ? (iconURL, iconData, draft.originalName) : nil, tint: tint)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { iconButtons }
                VStack(spacing: 8) { iconButtons }
            }
        }
    }

    @ViewBuilder private var iconButtons: some View {
        iconButton("Choose Photo") { showPhotos = true }
        iconButton("Choose File") { showFiles = true }
        if draft.iconID != nil {
            iconButton("Use Original") { withAnimation(Theme.smooth) { draft.iconID = nil } }
        }
    }

    private func iconButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .infoSurface(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: tint, strength: 0.13)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(draft.savingIcon)
        .accessibilityHint("Changes the icon")
    }

    private func useIcon(_ load: @escaping () async throws -> Data?) async {
        draft.savingIcon = true
        defer { draft.savingIcon = false }
        do {
            guard let data = try await load() else { throw CustomIconWriter.Failure.unreadable }
            let id = try await CustomIconWriter.save(data)
            withAnimation(Theme.smooth) {
                draft.pickedIcons.append(id)
                draft.iconID = id
            }
            // Cancelled meanwhile: the draft is gone and didn't take it.
            if draft.iconID != id { model.discardIcon(id) }
        } catch {
            iconError = true
        }
    }

    // MARK: Name and Bundle ID

    private var nameBox: some View {
        labelled("Name") {
            box(.name, invalid: nameMissing) {
                TextField("Name", text: $draft.name)
                    .font(.body)
                    .submitLabel(.done)
                    .focused($focus, equals: .name)
                    .accessibilityLabel("Name on the Home Screen")
                if focus == .name, !draft.name.isEmpty {
                    Button { draft.name = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -12)
                    .accessibilityLabel("Clear name")
                }
            }
            if nameMissing {
                errorLine("Give it a name.")
                    .padding(.horizontal, inset)
            }
        }
        .animation(Theme.smooth, value: nameMissing)
    }

    private var bundleIDBox: some View {
        labelled("Bundle ID") {
            box(.bundleID, invalid: idProblem != nil) {
                machineField("Bundle ID", text: bundleID, field: .bundleID, invalid: idProblem != nil, keyboard: .asciiCapable)
            }
            if let problem = idProblem {
                errorLine(problemText(problem))
                    .padding(.horizontal, inset)
            }
        }
        .animation(Theme.smooth, value: idProblem)
    }

    /// The ID it installs as. If you type the certificate's ID, that's the same as turning on its switch.
    private var bundleID: Binding<String> {
        Binding(get: { certificateID?.id ?? draft.bundleID }, set: { typed in
            guard typed != certificateID?.id ?? draft.bundleID else { return }
            if let suggestion, typed.trimmed.caseInsensitiveCompare(suggestion.id) == .orderedSame,
               !model.certificateStatus(id: suggestion.id, app: suggestion.app, team: suggestion.team).blocked {
                draft.bundleID = draft.originalID
                selectedCertificateID = suggestion
            } else {
                selectedCertificateID = nil
                draft.bundleID = typed
            }
        })
    }

    private func labelled(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.7))
                .padding(.horizontal, inset)
                .accessibilityHidden(true)
            content()
        }
    }

    private func box(_ field: Field, invalid: Bool, @ViewBuilder content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let focused = focus == field
        return HStack(spacing: 8) { content() }
            .padding(.horizontal, inset)
            .padding(.vertical, typeSize.isAccessibilitySize ? 10 : 4)
            .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 68 : 52)
            .background {
                // Black or white under the colour, so you can always read what you type.
                ZStack {
                    card.base.opacity(card.isLight ? 1 : 0.6)
                    Color.primary.opacity(card.isLight ? 0 : 0.1)
                }
                .clipShape(shape)
            }
            .overlay {
                shape.strokeBorder(invalid ? AnyShapeStyle(Theme.failure) : AnyShapeStyle(Color.primary.opacity(focused ? 0.55 : 0.16)),
                                   lineWidth: focused || invalid ? 1.5 : 1)
            }
            .animation(Theme.smooth, value: focused)
            .contentShape(shape)
            .onTapGesture { focus = field }
    }

    private func machineField(_ label: String, text: Binding<String>, field: Field, invalid: Bool,
                              quiet: Bool = false, keyboard: UIKeyboardType) -> some View {
        HStack(spacing: 8) {
            TextField(label, text: text)
                .font(Mono.font(.body))
                .foregroundStyle(invalid ? AnyShapeStyle(Theme.failure) : quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focus, equals: field)
                .lineLimit(1)
                // Shrink a long ID a bit before cutting off the end. The end is what tells two copies apart.
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.5 : 0.8)
                .accessibilityLabel(label)
                .accessibilityValue(invalid ? "\(text.wrappedValue), not valid" : text.wrappedValue)
            if invalid {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.failure)
                    .accessibilityHidden(true)
            }
        }
    }

    private func problemText(_ problem: CustomiseDraft.BundleIDProblem) -> String {
        switch problem {
        case .characters: "Letters, numbers, hyphens and dots only."
        case .fastSign: "That's FastSign's own bundle ID."
        case .taken: "Another app in your Library uses this bundle ID."
        }
    }

    private func errorLine(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.failure)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)
    }

    // MARK: Duplicate

    private var duplicate: some View {
        group {
            if let suggestion {
                CertificateIDToggle(choice: suggestion, selection: certificateSelection, titleFont: .body, spacing: 2)
                    .modifier(SwitchRow())
                separator
            }
            toggleRow("Duplicate", detail: "A second app with its own data.",
                      isOn: Binding(get: { draft.isCopy }, set: setCopy))
            if draft.isCopy {
                Group {
                    separator
                    toggleRow("Keep the app's links", detail: "Off sends links to the original instead. Sign-in that returns to the app may stop working.",
                              isOn: $draft.options.keepURLSchemes)
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.smooth, value: draft.isCopy)
    }

    private func setCopy(_ on: Bool) {
        withAnimation(Theme.smooth) {
            if on {
                model.duplicate(&draft)
            } else {
                draft.bundleID = draft.originalID
                model.settle(&draft)
            }
        }
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            group {
                // With one certificate there is nothing to pick.
                if model.certificates.count > 1 {
                    certificateRow
                    separator
                }
                notificationsRow
                separator
                toggleRow("Show in Files", detail: "Its documents appear in the Files app.", isOn: $draft.options.fileSharing)
                separator
                toggleRow("ProMotion", detail: "Up to 120 Hz on iPhones that have it.", isOn: $draft.options.proMotion)
                separator
                toggleRow("Game Mode", detail: "Asks iOS for Game Mode while it plays.", isOn: $draft.options.gameMode)
                separator
                toggleRow("Liquid Glass off", detail: "Experimental. Apps built for iOS 27 may ignore it.",
                          isOn: $draft.options.liquidGlassOff)
                separator
                versionRow
            }
        }
    }

    private var versionRow: some View {
        let field = machineField("Version", text: $draft.version, field: .version, invalid: versionInvalid,
                                 quiet: draft.version.trimmed == draft.originalVersion && focus != .version, keyboard: .numbersAndPunctuation)
        return VStack(alignment: .leading, spacing: 4) {
            if typeSize.isAccessibilitySize {
                Text("Version").font(.body).accessibilityHidden(true)
                field
            } else {
                HStack(spacing: 12) {
                    Text("Version").font(.body).layoutPriority(1).accessibilityHidden(true)
                    field.multilineTextAlignment(.trailing)
                }
            }
            if versionInvalid {
                errorLine("Numbers and dots only, like \(CustomiseRules.isValidVersion(draft.originalVersion) ? draft.originalVersion : "1.0").")
            }
        }
        .modifier(RowFrame())
        .contentShape(Rectangle())
        .onTapGesture { focus = .version }
        .animation(Theme.smooth, value: versionInvalid)
    }

    private var certificateRow: some View {
        let picked = model.pickedCertificate(draft.options)
        let value = Text(picked.map(Pass.holder) ?? "Same as Library")
            .font(.body)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        return Menu {
            Picker("Certificate", selection: Binding(get: { picked?.id }, set: { id in
                withAnimation(Theme.smooth) { draft.options.certificateID = id }
            })) {
                Text("Same as Library").tag(String?.none)
                ForEach(model.certificates.filter(CertificateFan.usable)) { certificate in
                    Text("\(Pass.holder(certificate)), \(model.certificateLabel(certificate))").tag(Optional(certificate.id))
                }
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Certificate").font(.body).foregroundStyle(Color.primary)
                    if let picked {
                        Text(model.certificateLabel(picked)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                value
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .modifier(RowFrame())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Certificate")
        .accessibilityValue(picked.map { "\(Pass.holder($0)), \(model.certificateLabel($0))" } ?? "Same as Library")
        .accessibilityHint("Used for every update of this app")
    }

    @ViewBuilder private var notificationsRow: some View {
        // The certificate's ID is a changed bundle ID too, though the draft keeps the app's own.
        if let reason = certificateID == nil ? model.notificationBlock(draft) : .changedBundleID {
            // Disabled controls get no taps: the whole row explains why instead.
            Button { block = reason } label: {
                toggleRow("Notifications", detail: reason == .changedBundleID ? "Off for a changed bundle ID." : nil,
                          isOn: .constant(false))
                    .disabled(true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Notifications")
            .accessibilityValue("Off, unavailable")
            .accessibilityHint(reason.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { block = reason }
        } else {
            toggleRow("Notifications", detail: nil, isOn: $draft.options.notifications)
        }
    }

    /// The certificate ID Get would install with, nil for a duplicate.
    private var certificateID: CertificateIDChoice? {
        draft.isCopy || suggestion != selectedCertificateID ? nil : selectedCertificateID
    }

    /// Always off for a copy, and turning it on means it isn't one any more.
    private var certificateSelection: Binding<CertificateIDChoice?> {
        Binding(get: { certificateID }, set: { choice in
            if choice != nil, draft.isCopy { setCopy(false) }
            withAnimation(Theme.smooth) { selectedCertificateID = choice }
        })
    }

    // MARK: Extensions

    @ViewBuilder private var extensionsSection: some View {
        if !extensions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                header("Extensions")
                let names = ExtensionNames.plain(extensions)
                group {
                    ForEach(Array(extensions.enumerated()), id: \.element) { i, ext in
                        if i > 0 { separator }
                        toggleRow(names[i].title, detail: names[i].detail, isOn: keep(ext))
                    }
                }
                Text("Turn one off to remove it. The app works without it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, inset)
            }
            .padding(.top, 26)
        }
    }

    private func keep(_ ext: String) -> Binding<Bool> {
        Binding(get: { !draft.options.removeExtensions.contains(ext) }, set: { on in
            if on { draft.options.removeExtensions.removeAll { $0 == ext } }
            else if !draft.options.removeExtensions.contains(ext) { draft.options.removeExtensions.append(ext) }
        })
    }

    // MARK: Cards and rows

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.subheadline)
            .foregroundStyle(Color.primary.opacity(0.7))
            .padding(.horizontal, inset)
            .accessibilityAddTraits(.isHeader)
    }

    private func group(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) { content() }
            .infoSurface(RoundedRectangle(cornerRadius: ConfigurePrint.radius, style: .continuous), tint: tint, strength: 0.13)
    }

    private var separator: some View { RowSeparator(leadingInset: inset) }

    private func toggleRow(_ title: String, detail: String?, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .modifier(SwitchRow())
    }

    // MARK: Get

    private var getBar: some View {
        ConfigureGetBar {
            if let place = problemElsewhere {
                Button { tab = place } label: { errorLine("Something in \(place.rawValue) needs fixing first.") }
                    .buttonStyle(.plain)
            } else {
                ConfigureAttention(checks: attention)
            }
            getButton.frame(maxWidth: column)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
    }

    @ViewBuilder private var getButton: some View {
        if model.pageAction(for: build, choice: certificateID) == .progress {
            // If this app's installing right now, show that.
            ConfigureGetButton(build: build, blocked: true, tint: tint, choice: certificateID)
        } else if model.isBusy {
            ConfigureGetFace(title: "Another install is running", symbol: nil, enabled: false) {}
        } else {
            let action = model.pageAction(for: build, choice: certificateID)
            // An installed app has nothing to open from here: Get signs it again with these choices.
            let shown: PageAction = draft.isCopy ? .get : action == .open ? .reinstall : action
            ConfigureGetFace(title: draft.isCopy ? "Get a Copy" : shown.title ?? "Get", symbol: shown.symbol,
                             enabled: model.isValid(draft) && attention.worst != .blocker, action: get)
        }
    }
}

/// How it'll look on the Home Screen, name cut off and all. A copy sits next to the original.
private struct HomePreview: View {
    let url: URL?
    let data: Data?
    let name: String
    let saving: Bool
    let original: (url: URL?, data: Data?, name: String)?
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ghost
            if let original {
                tile(url: original.url, data: original.data, name: original.name)
                app
            } else {
                app
                ghost
            }
            ghost
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                // Dark enough that the icon stands out, even though it's the same colour.
                Color(white: 0.12)
                LinearGradient(colors: [tint.opacity(0.36), tint.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: ConfigurePrint.radius, style: .continuous))
        }
        .animation(Theme.smooth, value: original == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On your Home Screen: " + (original.map { $0.name + " and " } ?? "") + name)
    }

    private var app: some View {
        tile(url: url, data: data, name: name)
            .overlay(alignment: .top) {
                if saving {
                    ZStack {
                        Squircle().fill(.black.opacity(0.45))
                        ProgressView().tint(.white)
                    }
                    .frame(width: 60, height: 60)
                }
            }
    }

    private func tile(url: URL?, data: Data?, name: String) -> some View {
        VStack(spacing: 6) {
            AppIcon(url: url, data: data, size: 60)
            // The Home Screen doesn't grow its names either.
            Text(name.isEmpty ? " " : name)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var ghost: some View {
        VStack(spacing: 10) {
            Squircle().fill(.white.opacity(0.14)).frame(width: 60, height: 60)
            Capsule().fill(.white.opacity(0.14)).frame(width: 36, height: 7)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A row's inset and height inside a card.
struct RowFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ConfigurePrint.inset)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
    }
}

struct SwitchRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            // The app's tint is white in dark mode, and then so is the switch. Knob and all.
            .tint(.green)
            .modifier(RowFrame())
    }
}

/// Fades the page out under Cancel and Done.
private struct FadeUnderBar: View {
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0.62), .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: geo.safeAreaInsets.top)
                Color.black
            }
            .ignoresSafeArea()
        }
    }
}

/// "YouTubeWidget" is just "Widget", unless there are two of those.
enum ExtensionNames {
    struct Name { var title: String; var detail: String? }

    static func plain(_ names: [String]) -> [Name] {
        let labels = names.map { name -> String in
            let file = name.hasSuffix(".appex") ? name : name + ".appex"
            let label = EncryptedCode.label(of: "PlugIns/" + file)
            let text = [label.what, label.noun].compactMap { $0 }.joined(separator: " ")
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        return names.indices.map { i in
            let duplicate = labels.filter { $0 == labels[i] }.count > 1
            let stem = names[i].hasSuffix(".appex") ? String(names[i].dropLast(6)) : names[i]
            return Name(title: labels[i], detail: duplicate ? stem : nil)
        }
    }
}

extension AppModel {
    /// A draft that can be committed: a usable bundle ID, a numeric version and a name.
    func isValid(_ draft: CustomiseDraft) -> Bool {
        bundleIDProblem(draft) == nil && draft.versionOK && !draft.name.trimmed.isEmpty && !draft.savingIcon
    }
}
