import Foundation

/// The tweaks in one build, the well-known ones first, and how many fixes for sideloading.
struct BuildTweaks: Hashable {
    var shown: [TweakInfo] = []
    var fixes = 0
    /// There's something in there without a name we can show, but you should know what it does.
    var premium = false
    var blocksAds = false
    var uploaderPopup = false

    init(_ build: CatalogueBuild) {
        let facts = build.facts
        self.init(tweaks: facts?.tweaks, injected: facts?.injected, ids: facts?.tweakIds)
    }

    init(tweaks: [String]? = nil, injected: [String]?, ids: [String: String]? = nil) {
        let resolved = TweakLibrary.resolve(tweaks: tweaks, injected: injected, tweakIds: ids)
        shown = resolved.shown
        fixes = resolved.fixes
        premium = resolved.premium
        blocksAds = resolved.blocksAds
        uploaderPopup = resolved.uploaderPopup
    }

    var isEmpty: Bool { shown.isEmpty && !premium && !blocksAds && !uploaderPopup }
}

extension AppGroup {
    /// Every distinct build, the current one included, in the group's order (newest first).
    func allDistinctBuilds() -> [CatalogueBuild] { distinctBuilds(excluding: nil) }

    func isSameBuild(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Bool {
        (variant(of: a) ?? "").lowercased() == (variant(of: b) ?? "").lowercased()
    }

    func buildTitle(_ build: CatalogueBuild) -> String { variant(of: build) ?? "\(name) \(build.version)" }
}
