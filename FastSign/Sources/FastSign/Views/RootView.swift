import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Whether the install shows as a sheet. Decided when it opens, so it doesn't change if you resize.
    @ViewState private var installAsSheet = false

    var body: some View {
        @Bindable var model = model
        tabs
            .background(Theme.canvas.ignoresSafeArea())
            #if DEBUG
            .overlay(alignment: .center) {
                if DownloadTest.on {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text("DLTEST " + DownloadTest.line).font(.caption.monospaced()).padding(8).background(.red)
                    }
                }
            }
            #endif
            .modifier(LifeCycle())
            #if DEBUG
            .modifier(LaunchLens())
            #endif
            .fullScreenCover(isPresented: Binding(get: { model.showInstallSheet && !installAsSheet },
                                                  set: { model.showInstallSheet = $0 }),
                             onDismiss: { model.endedSessionClosed() }) {
                if let session = model.session {
                    // Reinstall all hands the screen from one app to the next: a fresh view per session.
                    InstallScreen(session: session).id(session.id)
                }
            }
            .modifier(PadInstallSheet(isPresented: Binding(get: { model.showInstallSheet && installAsSheet },
                                                           set: { model.showInstallSheet = $0 })))
            .onChange(of: sizeClass, initial: true) { _, _ in
                if !model.showInstallSheet { choosePresentation() }
            }
            .onChange(of: model.showInstallSheet) { _, shown in
                if !shown { choosePresentation() }
            }
            .modifier(RootSheets())
            .modifier(RootAlerts())
            #if DEBUG
            .overlay(alignment: .top) {
                if let lens = model.backgroundLens { BackgroundLensPanel(lens: lens) }
            }
            #endif
            .sensoryFeedback(.impact(weight: .light), trigger: model.getTaps)
            .sensoryFeedback(.success, trigger: model.successes)
            .sensoryFeedback(.warning, trigger: model.warnings)
            .modifier(WindowDrop())
    }

    private func choosePresentation() {
        installAsSheet = Device.isPad && sizeClass == .regular
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var model = model
        if #available(iOS 18, *), Device.isPad {
            PadTabView()
        } else if #available(iOS 18, *) {
            TabView(selection: $model.tab) {
                Tab(DiscoverView.title, systemImage: "square.grid.2x2.fill", value: AppTab.browse) { DiscoverView() }
                Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) { LibraryView() }
                Tab(value: AppTab.search, role: .search) { SearchView() }
            }
            .modifier(MinimiseTabBar())
            .modifier(TabBarSearch())
        } else {
            TabView(selection: $model.tab) {
                DiscoverView()
                    .tabItem { Label(DiscoverView.title, systemImage: "square.grid.2x2.fill") }
                    .tag(AppTab.browse)
                LibraryView()
                    .tabItem { Label("Library", systemImage: "square.stack.3d.up.fill") }
                    .tag(AppTab.library)
                SearchView()
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(AppTab.search)
            }
        }
    }
}

// MARK: - What the root puts up and keeps going

/// The catalogue, certificate checks and update checks, kept going while FastSign is.
private struct LifeCycle: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task {
                await model.catalogue.load()
                if UIApplication.shared.applicationState != .background { model.keeper.start() }
            }
            .task {
                // After the first frame, so a link that opened FastSign has put its own screen up.
                try? await Task.sleep(for: .seconds(1))
                model.offerEarlyAccess()
                model.offerFasterSigning()
            }
            .task {
                // "FastSign 1.3 is available". Not on top of anything else.
                try? await Task.sleep(for: .seconds(3))
                await model.launchSelfUpdateCheck()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.noteLateLandings()
                    model.refreshEngine()   // apps deleted or installed while away, certificates checked
                    model.keeper.start()
                    Task { await model.launchSelfUpdateCheck() }
                    Task {
                        // A link that brought FastSign forward puts its own screen up first.
                        try? await Task.sleep(for: .seconds(1))
                        model.offerEarlyAccess()
                        model.offerFasterSigning()
                    }
                }
                // If iOS closes us it keeps a screenshot, and shows it the next time you open FastSign. That looks like
                // an app page opening by itself. So don't let it take one.
                if phase == .background {
                    UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch()
                    model.keeper.stop()
                    BackgroundRefresh.schedule()
                    #if DEBUG
                    BackgroundRefresh.runNowIfAsked()
                    #endif
                }
            }
    }
}

#if DEBUG
/// The launch arguments that open something by themselves.
private struct LaunchLens: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .task {
                // Unstructured, so a re-render that restarts this task can't cancel the lens halfway.
                if let lens = UserDefaults.standard.string(forKey: "FSLens"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.openLens(lens) }
                }
                // `-FSOpenURL <link>` acts like you tapped a link, because pymobiledevice3 can't do that.
                // `-FSSelfUpdateAuto YES` starts an update by itself.
                if UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.autoStartSelfUpdate() }
                }
                if let link = UserDefaults.standard.string(forKey: "FSOpenURL"), let url = URL(string: link), !model.lensStarted {
                    model.lensStarted = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        model.handle(url: url)
                    }
                }
            }
    }
}
#endif

/// The first-launch screens, and what a link or a file opens.
private struct RootSheets: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .fullScreenCover(isPresented: $model.showOnboarding) {
                WelcomeView()
            }
            .sheet(isPresented: $model.showEarlyAccess, onDismiss: { model.earlyAccessClosed() }) {
                EarlyAccessSheet().padSheet()
            }
            .sheet(isPresented: $model.showCertificateSheet) {
                NavigationStack { CertificateImportView(initialFiles: []) }
                    .padSheet()
            }
            .sheet(item: $model.sourceLink) { request in
                AddSourceSheet(request: request).padSheet()
            }
            .sheet(item: $model.inbound) { inbound in
                Group {
                    switch inbound {
                    case .certificate(let files):
                        NavigationStack { CertificateImportView(initialFiles: files) }
                    }
                }
                .padSheet()
            }
    }
}

/// The questions and notices that can come up on any screen.
private struct RootAlerts: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        @Bindable var selfUpdate = model.selfUpdate
        content
            .alert("Install didn't finish", isPresented: Binding(isPresent: $model.interruptedNotice)) {
                if let attempt = AttemptLog.store.all().first {
                    Button("Copy Log") { UIPasteboard.general.string = AttemptLog.report(attempt) }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.interruptedNotice ?? "")
            }
            .alert(selfUpdate.notice?.title ?? "FastSign", isPresented: Binding(isPresent: $selfUpdate.notice)) {
                if selfUpdate.notice?.showLog == true {
                    Button("Copy Log") { UIPasteboard.general.string = selfUpdate.lastLog }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(selfUpdate.notice?.message ?? "")
            }
            .alert(model.fasterSigningOffer?.title ?? "FastSign", isPresented: Binding(isPresent: $model.fasterSigningOffer)) {
                Button("Turn On") { FasterSigningOffer().turnOn() }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text(model.fasterSigningOffer?.message ?? "")
            }
            .alert("FastSign \(selfUpdate.prompt?.version?.title ?? "") is available",
                   isPresented: Binding(get: { selfUpdate.prompt != nil && selfUpdate.notice == nil
                                            && model.interruptedNotice == nil && model.fasterSigningOffer == nil },
                                        set: { if !$0 { selfUpdate.prompt = nil } }),
                   presenting: selfUpdate.prompt) { offer in
                Button(SelfUpdateLive.updatesItself ? "Update" : "Open Website") { model.startPromptedSelfUpdate(offer) }
                Button("Skip This Version") { selfUpdate.skip(offer) }
                Button("Later", role: .cancel) { selfUpdate.later() }
            } message: { offer in
                if SelfUpdateLive.updatesItself {
                    Text(offer.notes ?? "A newer version of FastSign is ready. Your certificates and apps stay.")
                } else {
                    Text(SelfUpdate.browserSteps(iOSMajor: SelfUpdateLive.iOSMajor))
                }
            }
            .alert("Certificate ID unavailable", isPresented: Binding(isPresent: $model.certificateIDError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.certificateIDError ?? "")
            }
            .alert("Couldn't open that", isPresented: Binding(isPresent: $model.importError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
    }
}

// MARK: - Tab bar

/// On iOS 26 the keyboard comes up when you tap Search. `.searchable` has to be on SearchView and not on the TabView.
/// If it's there, Discover jumps by 2.67 pt whenever you pull. That took a while to find.
struct TabBarSearch: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.tabViewSearchActivation(.searchTabSelection)
        } else {
            content
        }
    }
}

/// The tab bar gets smaller when you scroll. From 26.1 an install that's running sits on top of it, tap it to go back.
struct MinimiseTabBar: ViewModifier {
    @Environment(AppModel.self) private var model
    /// With a sidebar, that goes at the bottom of the sidebar.
    var inSidebar = false

    private var fixedTabs: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "FSFixedTabs")
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(fixedTabs ? .never : .onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.showsInstallBar && !inSidebar) {
                    InstallAccessory()
                }
        } else if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(fixedTabs ? .never : .onScrollDown)
        } else {
            content
        }
    }
}

struct InstallAccessory: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.session {
            Button { model.showInstallSheet = true } label: {
                HStack(spacing: 10) {
                    AppIcon(url: session.iconURL, data: session.iconPNG, size: 28)
                    Text(session.request.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Group {
                        if session.failure != nil {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.failure)
                        } else if session.isDone {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.limeText)
                        } else {
                            LiveRing(session: session, size: 22, lineWidth: 2.5)
                        }
                    }
                    .font(.system(size: 20))
                    .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(session.request.title), show install")
        }
    }
}
