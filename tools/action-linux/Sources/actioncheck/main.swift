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

// MARK: The button

check(PageAction.resolve(versionOrder: 1) == .update, "newer is Update")
check(PageAction.resolve(versionOrder: 0) == .reinstall, "the same version is Reinstall")
check(PageAction.resolve(versionOrder: -1) == .reinstall, "older is Reinstall")
for order in [-1, 0, 1] {
    check(PageAction.resolve(versionOrder: order, isSomethingElse: true) == .get, "something else is Get, whichever version is higher")
}
check([PageAction.get, .update, .reinstall].map(\.title) == ["Get", "Update", "Reinstall"], "labels")
check(PageAction.progress.title == nil && PageAction.blocked.title == nil, "progress and blocked draw their own copy")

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
