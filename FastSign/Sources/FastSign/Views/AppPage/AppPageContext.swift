import SwiftUI

/// Everything the page needs, worked out once.
struct AppPageContext {
    /// The app: clean name, every build (newest upload first), icon.
    let group: AppGroup
    /// The build Get installs right now. Changes when `select` is called.
    let build: CatalogueBuild
    /// Every distinct build of the app, the current one included, newest first.
    let builds: [CatalogueBuild]
    let iconURL: URL?
    /// An imported IPA's own icon, when the page shows a file rather than the catalogue.
    let iconPNG: Data?
    /// The icon's dominant colour (nil until it has loaded).
    let palette: IconPalette?
    /// What the app is, and what the uploader says about this build.
    let about: AppDescription
    /// Pre-flight warnings and blockers for this build (empty when all is fine).
    let attention: [PreflightCheck]
    let checked: Bool
    /// A blocker means Get can't work for this build.
    let blocked: Bool
    /// The page shows an IPA opened from Files, not a catalogue app.
    let imported: Bool
    /// Open Customise for this build.
    let customise: () -> Void
    /// Make another build the current one.
    let select: (CatalogueBuild) -> Void

    var appName: String { group.name }
    /// "YTKACE 1.2.2", or "YouTube 21.50.4" for a plain build.
    func title(of build: CatalogueBuild) -> String { group.buildTitle(build) }
    /// The tweak build's own name ("YTKACE 1.2.2"), nil for the plain app.
    func variant(of build: CatalogueBuild) -> String? { imported ? nil : group.variant(of: build) }
    /// The tweaks in a build, the well-known ones first, and how many fixes.
    func tweaks(of build: CatalogueBuild) -> BuildTweaks { BuildTweaks(build) }
    func isCurrent(_ other: CatalogueBuild) -> Bool { group.isSameBuild(other, build) }
    /// "5 days ago", "12 Nov", "Mar 2025".
    func age(of build: CatalogueBuild) -> String? { imported ? nil : Fmt.age(build.date) }
    /// The app's colour, tamed for a dark canvas.
    var tint: Color { AppPageView.tint(palette) }
}
