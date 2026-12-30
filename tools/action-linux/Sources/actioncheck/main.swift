import Foundation

nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL: \(what())")
    }
}

func id(_ variant: String? = nil, known: Bool = true, _ url: String? = nil, feed: String? = nil) -> PageBuildIdentity {
    PageBuildIdentity(variant: variant, variantKnown: known, downloadURL: url.flatMap(URL.init(string:)), feedID: feed)
}
func action(_ order: Int, _ selected: PageBuildIdentity, _ installed: PageBuildIdentity,
            reapply: Bool = false) -> PageAction {
    PageAction.resolve(versionOrder: order, selected: selected, installed: installed, needsReapply: reapply)
}

// MARK: Basic actions

let plainA = id(nil, "https://repo.example/a.ipa")
let plainAOther = id(nil, "https://repo.example/b.ipa")
let tweakA = id("YTKACE 1.2.2", "https://repo.example/tweak.ipa")
let tweakB = id("Tweaks 1.0", "https://repo.example/tweak2.ipa")

check(action(1, tweakB, plainA) == .update, "newer version is Update")
check(action(1, tweakB, plainA, reapply: true) == .update, "newer version stays Update even when reapply is needed")
check(action(0, plainA, plainA) == .open, "same version, same file is Open")
check(action(0, tweakA, plainA) == .reinstall, "same version, plain installed and tweak picked is Reinstall")
check(action(0, plainA, tweakA) == .reinstall, "same version, tweak installed and plain picked is Reinstall")
check(action(0, tweakB, tweakA) == .reinstall, "same version, different tweak picked is Reinstall")
check(action(0, tweakA, tweakA) == .open, "same version, same tweak and file is Open")
check(action(0, plainA, plainAOther) == .reinstall, "same version, plain app from another file is Reinstall")
check(action(0, tweakA, id("YTKACE 1.2.2", "https://repo.example/other.ipa")) == .reinstall,
      "same variant, different file is Reinstall")
check(action(0, plainA, plainA, reapply: true) == .reinstall, "customisation changed is Reinstall")
check(action(0, tweakA, tweakA) == .open, "same tweak and file is Open after URL change")
check(action(0, id(nil, "https://repo.example/same.ipa"), id("YTKACE 1.2.2", "https://repo.example/same.ipa")) == .open,
      "same file wins over a differing variant")
check(action(0, tweakB, plainA, reapply: true) == .reinstall, "different same-version build with customisation is Reinstall")
check(action(-1, plainA, tweakB) == .open, "older version keeps existing Open fallback")
check(action(-1, plainA, tweakB, reapply: true) == .reinstall, "older version with changed customisation stays Reinstall")
check(action(0, plainA, plainA) != .get, "installed app never shows Get")
check(action(1, plainA, plainA) != .get, "update never shows Get")

for order in [-1, 0, 1] {
    check(PageAction.resolve(versionOrder: order, selected: id(nil, "file:///new.ipa"), installed: id(nil, known: false), needsReapply: false, isFile: true)
          == (order > 0 ? .update : .reinstall), "a file you opened never says Open (version \(order))")
    check(PageAction.resolve(versionOrder: order, selected: tweakB, installed: tweakA, needsReapply: true, isSomethingElse: true) == .get,
          "something else is Get, whichever version is higher")
}

// MARK: Labels

check(PageAction.get.title == "Get", "Get keeps its label")
check(PageAction.update.title == "Update", "Update keeps its label")
check(PageAction.reinstall.title == "Reinstall", "Reinstall keeps its label")
check(PageAction.open.title == "Open", "Open keeps its label")
check(PageAction.reinstall.title != PageAction.open.title, "Reinstall and Open never share a label")
check(PageAction.get.symbol != nil && PageAction.update.symbol == "arrow.clockwise"
      && PageAction.reinstall.symbol == "arrow.clockwise" && PageAction.open.symbol == nil,
      "symbols follow the existing button")
check(PageAction.progress.title == nil && PageAction.blocked.title == nil, "progress and blocked draw their own copy")

// MARK: Feed ids and hosted token rotation

let hostedOld = id("YTKACE 1.2.2", "https://fastsign.dev/d/token123/uploads/ytkace.ipa?x=1", feed: "build-1")
let hostedNew = id("YTKACE 1.2.2", "https://fastsign.dev/d/abcdef/uploads/ytkace.ipa?y=2", feed: "build-1")
let hostedNewNoID = id("YTKACE 1.2.2", "https://fastsign.dev/d/abcdef/uploads/ytkace.ipa")
let hostedDifferent = id("YTKACE 1.2.2", "https://fastsign.dev/d/abcdef/uploads/other.ipa")
check(PageBuildIdentity.location(of: URL(string: "https://fastsign.dev/d/token123/uploads/ytkace.ipa?x=1")!)
      == PageBuildIdentity.location(of: URL(string: "https://fastsign.dev/d/abcdef/uploads/ytkace.ipa?y=2")!),
      "hosted token and query do not change the file location")
check(PageBuildIdentity.location(of: URL(string: "https://FASTSIGN.dev/d/t/uploads/a.ipa")!)
      == "fastsign.dev/d/uploads/a.ipa", "host is case-insensitive and token is removed")
check(PageBuildIdentity.location(of: URL(string: "https://fastsign.dev/d/t/uploads/a.ipa")!)
      != PageBuildIdentity.location(of: URL(string: "https://fastsign.dev/d/t/uploads/b.ipa")!),
      "different hosted file names stay different")
check(PageBuildIdentity.location(of: URL(string: "https://repo.example/a.ipa")!)
      != PageBuildIdentity.location(of: URL(fileURLWithPath: "/tmp/a.ipa")), "remote and local files differ")
check(PageBuildIdentity.location(of: URL(fileURLWithPath: "/tmp/./a.ipa"))
      == PageBuildIdentity.location(of: URL(fileURLWithPath: "/tmp/a.ipa")), "local paths are standardised")
check(action(0, hostedNew, hostedOld) == .open, "same feed build across hosted token rotation is Open")
check(action(0, hostedNewNoID, hostedOld) == .open, "same hosted file without feed ids is Open")
check(action(0, hostedDifferent, hostedOld) == .reinstall, "different hosted file is Reinstall")
check(action(0, id(nil, "https://fastsign.dev/d/t/uploads/plain.ipa", feed: "f2"),
             id(nil, "https://fastsign.dev/d/t/uploads/plain.ipa", feed: "f1")) == .open,
      "same file wins over differing feed ids")

// MARK: Variants, whitespace and uncertain identity

check(id("  YTKACE   1.2.2 ", "https://x/a.ipa").variant.map(PageBuildIdentity.normalisedVariant) == "ytkace 1.2.2",
      "variant whitespace collapses")
check(action(0, id("ytkace 1.2.2", "https://x/a.ipa"), id("YTKACE 1.2.2")) == .open,
      "same variant with one missing link is Open")
check(action(0, id(nil, known: true, "https://x/a.ipa"), id("YTKACE 1.2.2", known: false, "https://x/b.ipa")) == .reinstall,
      "known plain versus known tweak is Reinstall even when one variant is uncertain")
check(action(0, id(nil, known: false, "https://x/a.ipa"), id(nil, known: false, "https://x/b.ipa")) == .reinstall,
      "different known links are Reinstall even without variants")
check(action(0, id(nil, known: false, "https://x/a.ipa"), id(nil, known: false, nil)) == .open,
      "missing link and unknown variant falls back to Open")
check(action(0, id("YTKACE 1.2.2", known: false, nil), id("YTKACE 1.2.2", known: false, nil)) == .open,
      "two unknown variants fall back to Open")
check(action(0, id("YTKACE 1.2.2", known: false, "https://x/a.ipa"), id("Other 1.0", known: false, nil)) == .open,
      "unknown variant with one link stays Open")
check(action(0, id("YTKACE 1.2.2", known: false, "https://x/a.ipa"),
             id("Other 1.0", known: false, "https://x/b.ipa")) == .reinstall,
      "different links decide even when variants are unknown")

// MARK: Resolution matrix

let cases: [(String, Int, PageBuildIdentity, PageBuildIdentity, Bool, PageAction)] = [
    ("same build in matrix", 0, plainA, plainA, false, .open),
    ("same build", 0, tweakA, tweakA, false, .open),
    ("same version other build", 0, tweakB, tweakA, false, .reinstall),
    ("newer", 1, tweakB, tweakA, false, .update),
    ("older", -1, tweakA, tweakB, false, .open),
    ("older customised", -1, tweakA, tweakB, true, .reinstall),
    ("uncertain", 0, id(nil, known: false, nil), id(nil, known: false, nil), false, .open),
]
for (name, order, selected, installed, reapply, want) in cases {
    check(action(order, selected, installed, reapply: reapply) == want, "matrix: \(name)")
}

typealias Policy = CertificateIDPolicy
for app in ["com.google.ios.youtube", "com.google.ios.youtubemusic", "com.spotify.client"] {
    check(Policy.suggested(app: app, feedID: "1", flag: nil), "legacy feed suggestion for \(app)")
    check(!Policy.suggested(app: app, feedID: "1", flag: false), "server can disable a suggestion")
}
check(!Policy.suggested(app: "other", feedID: "1", flag: nil), "other apps default off")
check(!Policy.suggested(app: "com.spotify.client", feedID: nil, flag: true), "external source ignored")
check(Policy.suggested(app: "other", feedID: "1", flag: true), "server can recommend a new app")
for app in ["com.google.ios.youtube", "com.google.ios.youtubemusic", "com.spotify.client", "com.Spotify.client"] {
    check(Policy.suggested(app: app, feedID: nil, flag: nil, imported: true), "imported \(app) is offered the certificate ID")
}
check(!Policy.suggested(app: "other", feedID: nil, flag: nil, imported: true), "other imported apps aren't")
for invalid in ["TEAM.*", "TEAM.com.*", "OTHER.com.app", "TEAM.", "TEAM.com..app"] {
    check(Policy.target(invalid, team: "TEAM") == nil, "invalid profile \(invalid)")
}
check(Policy.target("TEAM.com.app", team: "TEAM") == "com.app", "explicit profile")
for (installed, owner, team, expected): (Bool?, Bool?, Bool, Policy.Status) in [
    (nil, nil, false, .uncertain), (true, nil, false, .occupied), (true, false, true, .occupied),
    (true, true, false, .occupied), (true, true, true, .existing), (false, false, false, .available),
    (nil, false, true, .occupied)
] {
    check(Policy.status(id: "com.app", ownID: "com.fastsign", installed: installed, knownOwner: owner, sameTeam: team) == expected, "occupancy \(expected)")
}
check(Policy.status(id: "com.app", ownID: "com.fastsign", installed: nil, knownOwner: true, sameTeam: true, seen: false) == .uncertain,
      "occupancy: on record but not seen isn't already installed")
check(Policy.status(id: "com.app", ownID: "com.fastsign", installed: true, knownOwner: true, sameTeam: true, seen: false) == .existing,
      "occupancy: iOS says it's there")
check(Policy.status(id: "com.app", ownID: "com.fastsign", installed: true, knownOwner: false, sameTeam: true, seen: false) == .occupied,
      "occupancy: another app iOS can see keeps it")
check(Policy.status(id: "COM.APP", ownID: "com.app", installed: false, knownOwner: nil, sameTeam: false) == .own, "own ID always blocked")

listingChecks()
lateChecks()
appIDChecks()
certificateChecks()

print("actioncheck: \(checks) checks, \(failures) failed")
if failures > 0 { exit(1) }
