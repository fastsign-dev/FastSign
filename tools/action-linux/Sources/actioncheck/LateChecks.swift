import Foundation

// An install that lands after FastSign gave up on it (LateRecords in InstalledApp.swift).

func lateChecks() {
    func app(_ id: String, scheme: String?, version: String = "1", file: String? = nil, at: Date = Date()) -> InstalledApp {
        var a = InstalledApp(installedBundleID: id, originalBundleID: id, name: id, version: version, secondCopy: false, installedAt: at)
        a.checkScheme = scheme
        a.importedIPA = file
        return a
    }
    var attempt = InstallAttempt()
    attempt.bundleID = "com.big.game.2"
    attempt.checkScheme = "fsck03"
    attempt.new.version = "60.1"
    attempt.new.teamID = "TEAM"
    attempt.landedAt = Date(timeIntervalSince1970: 5)

    let waiting = LateRecords.adding(app("com.big.game.2", scheme: "fsck03", file: "abc/game.ipa"), to: [])
    let first = LateRecords.landed(attempt, waiting: waiting, library: [app("com.other", scheme: "fsck01")])
    check(first?.map(\.id) == ["com.big.game.2", "com.other"], "late: a first install joins Library")
    check(first?[0].importedIPA == "abc/game.ipa" && first?[0].version == "60.1" && first?[0].teamID == "TEAM"
          && first?[0].installedAt == attempt.landedAt, "late: with its file, version, team and time")
    check(first?[1].checkScheme == "fsck01", "late: other apps keep their scheme")

    let reused = LateRecords.landed(attempt, waiting: waiting, library: [app("com.gone", scheme: "fsck03")])
    check(reused?.count == 2 && reused?[1].checkScheme == nil, "late: a deleted app's record gives the scheme up")

    let library = [app("com.other", scheme: "fsck01"), app("COM.big.game.2", scheme: "fsck00", version: "59", file: "old/game.ipa")]
    let update = LateRecords.landed(attempt, waiting: waiting, library: library)
    check(update?.count == 2 && update?[1].checkScheme == "fsck03" && update?[1].importedIPA == "abc/game.ipa",
          "late: an update replaces its record in place")
    let unsaved = LateRecords.landed(attempt, waiting: [], library: library)
    check(unsaved?[1].checkScheme == "fsck03" && unsaved?[1].version == "60.1", "late: with nothing waiting, the old record is corrected")
    var carried = waiting[0], older = library[1]
    carried.inside = ["Taurus.dylib"]
    carried.version = "60"
    older.inside = ["Vitrine.dylib"]
    check(LateRecords.landed(attempt, waiting: [carried], library: [older])?[0].inside == ["Taurus.dylib"], "late: what was inside it is kept")
    check(LateRecords.landed(attempt, waiting: [], library: [older])?[0].inside == nil, "late: the old copy's contents aren't")
    check(LateRecords.landed(attempt, waiting: [], library: []) == nil, "late: nothing known, nothing invented")
    check(LateRecords.landed(attempt, waiting: [app("com.big.game.2", scheme: "fsck07")], library: []) == nil,
          "late: another attempt's record isn't used")

    check(LateRecords.adding(app("COM.BIG.GAME.2", scheme: "fsck05"), to: waiting).map(\.checkScheme) == ["fsck05"], "late: one record per app")
    check(LateRecords.current([app("a", scheme: "fsck05", at: Date(timeIntervalSinceNow: -49 * 3600)), app("b", scheme: "fsck06")]).map(\.id) == ["b"],
          "late: none wait for ever")
}

/// The same certificate with another profile can give an app another App ID. iOS won't install that over the old one.
func appIDChecks() {
    func cert(_ appID: String, team: String = "TEAM") -> Certificate {
        Certificate(id: "aa", name: "n", teamID: team, teamName: "", kind: .adHoc, applicationIdentifier: appID, expires: Date(),
                    deviceCount: 1, includesThisDevice: true, grantedEntitlements: [], appGroups: [])
    }
    func changes(_ from: String, _ to: Certificate, _ bundle: String = "com.a.b", whole: Bool = true) -> Bool {
        InstallAttempt.changesAppID(profile: from, team: "TEAM", to: to, bundleID: bundle, whole: whole)
    }
    check(!changes("TEAM.*", cert("TEAM.*")), "App ID: wildcard to wildcard stays")
    check(changes("TEAM.*", cert("TEAM.com.car.app")), "App ID: wildcard to an explicit one changes")
    check(changes("TEAM.com.car.app", cert("TEAM.*")), "App ID: and back again")
    check(!changes("TEAM.*", cert("TEAM.com.a.b")), "App ID: an explicit one for this very app is the same")
    check(!changes("TEAM.com.car.app", cert("TEAM.com.car.app")), "App ID: a renewed profile keeps it")
    check(!changes("", cert("TEAM.*")), "App ID: unknown warns of nothing")
    check(!changes("TEAM.*", cert("TEAM.*"), whole: false), "App ID: the profile's own stays too")
    check(changes("TEAM.*", cert("TEAM.com.a.b"), whole: false), "App ID: one for this very app isn't the wildcard")
}
