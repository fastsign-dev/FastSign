import Foundation

// What Copy Log says about an install, and noticing when iOS holds an update back.
func runAttemptTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default
    let start = Date(timeIntervalSince1970: 1_798_000_000)
    let team = "AB12CD34EF", salt = "test-salt"

    func update() -> InstallAttempt {
        var a = InstallAttempt(startedAt: start)
        a.name = "MyNotes"; a.bundleID = "com.example.notes"; a.source = "imported"
        a.model = "iPhone17,2"; a.iOS = "27.0.1"; a.fastSign = "1.2 (10)"
        a.freeBytes = 40_000_000_000; a.signedBytes = 58_000_000
        a.stage = .installing; a.outcome = .failed; a.message = "The update didn't finish."
        a.replacing = true; a.checkScheme = "fsck03"; a.proxyWorks = false
        a.old = .init(present: true, version: "1.0", build: "1", teamID: team, appID: team + ".com.example.notes",
                      certificateID: String(repeating: "a", count: 64), profileID: "11111111-2222-3333-4444-555555555555")
        a.new = a.old
        a.new.version = "1.1"; a.new.build = "2"; a.new.kind = "enterprise"
        a.new.expires = start.addingTimeInterval(86400 * 100); a.new.revoked = false; a.new.deviceIncluded = true
        a.linkOpenedAt = start + 3; a.firstRequestAt = start + 5; a.lastByteAt = start + 6; a.sentPercent = 100
        a.askedToCloseAt = start + 15; a.endedAt = start + 370; a.lastAliveAt = start + 370
        return a
    }
    func report(_ a: InstallAttempt, _ recent: [InstallAttempt] = []) -> String {
        AttemptReport.text(a, recent: recent, salt: salt, now: start + 400, timeZone: TimeZone(identifier: "UTC")!)
    }

    // MARK: Disk
    do {
        let store = AttemptStore(folder: work.appendingPathComponent("attempts"))
        var a = update()
        a.add("one")
        store.save(a)
        t.check(store.all() == [a], "attempt: saves and reloads unchanged")
        try Data("{\"id\":\"cut".utf8).write(to: store.folder.appendingPathComponent("broken.json"))
        t.check(store.all().count == 1, "attempt: a cut-off file is skipped")
        for i in 1...14 { var b = InstallAttempt(startedAt: start + Double(i)); b.outcome = .installed; store.save(b) }
        store.prune()
        let left = try fm.contentsOfDirectory(atPath: store.folder.path)
        t.check(left.count == 10 && store.all().first?.startedAt == start + 14, "attempt: the newest ten are kept, broken files go", "\(left.count)")

        var running = InstallAttempt(startedAt: start + 50)
        running.stage = .installing; running.checkScheme = "fsck05"; running.lastAliveAt = start + 60
        store.save(running)
        store.closeInterrupted()
        let closed = store.all().first
        t.check(closed?.outcome == .interrupted && closed?.endedAt == start + 60, "attempt: a run cut off by a kill is marked at launch")

        t.check(store.reservedSchemes(now: start + 100) == ["fsck05"], "schemes: an unfinished install keeps its scheme")
        t.check(AttemptStore.freeScheme(["fsck05", "fsck06"], reserved: ["fsck05"], answers: { _ in false }) == "fsck06", "schemes: a retry passes over it")
        t.check(AttemptStore.freeScheme(["fsck05"], reserved: ["fsck05"], answers: { _ in false }) == "fsck05", "schemes: reserved beats none")
        t.check(AttemptStore.freeScheme(["fsck05"], reserved: [], answers: { _ in true }) == nil, "schemes: never one an app answers")
        t.check(store.noteLateLandings(now: start + 100, answers: { _ in false }).isEmpty, "late: not there yet")
        t.check(store.noteLateLandings(now: start + 49 * 3600, answers: { _ in true }).isEmpty, "late: only looked for 48 hours")
        let landed = store.noteLateLandings(now: start + 100, answers: { $0 == "fsck05" })
        t.check(landed.count == 1 && store.all().first?.outcome == .landedLate, "late: found and recorded")
        t.check(store.noteLateLandings(now: start + 101, answers: { _ in true }).isEmpty && store.reservedSchemes(now: start + 101).isEmpty,
                "late: told once, scheme released")

        var many = InstallAttempt()
        for i in 0..<900 { many.add("line \(i) " + String(repeating: "x", count: 300)) }
        t.check(many.lines.count <= 300 && many.lines.reduce(0) { $0 + $1.utf8.count } <= 40_000 && many.lines[0].hasPrefix("line 0 ")
                && many.lines.last!.hasPrefix("line 899 "), "attempt: long logs lose the middle, not the ends", "\(many.lines.count)")
    }

    // MARK: What it fits
    do {
        func fits(_ change: (inout InstallAttempt) -> Void) -> String { var a = update(); change(&a); return AttemptReport.fits(a) }
        func has(_ text: String, _ part: String, _ name: String) { t.check(text.contains(part), "fits: \(name)", text) }
        has(fits { _ in }, "holding the update", "a still update with the same IDs")
        has(fits { $0.askedToCloseAt = nil }, "Unknown", "nothing matches: unknown")
        has(fits { $0.replacing = false; $0.proxyWorks = true }, "Unknown", "a first install is never blamed on an open app")
        has(fits { $0.replacing = false }, "can't see", "refused where iOS hides other apps")
        has(fits { $0.outcome = .landedLate }, "waited for it to close", "landed later")
        has(fits { $0.outcome = .installed }, "Nothing wrong", "installed")
        has(fits { $0.outcome = .cancelled }, "Cancelled", "cancelled")
        has(fits { $0.stage = .downloading }, "before Apple's prompt", "download")
        has(fits { $0.stage = .prompt; $0.outcome = .interrupted }, "never asked", "never fetched")
        has(fits { $0.stage = .copying }, "part way", "stalled")
        has(fits { $0.new.revoked = true }, "revoked", "revoked")
        has(fits { $0.new.expires = start }, "expired", "expired")
        has(fits { $0.new.deviceIncluded = false }, "profile", "phone not in the profile")
        has(fits { $0.new.teamID = "ZZ99ZZ99ZZ" }, "another team", "another team")
        has(fits { $0.new.appID = team + ".com.other" }, "different App ID", "another App ID")
        has(fits { $0.old.appID = nil }, "holding the update", "an unknown App ID isn't a difference")
        has(fits { $0.freeBytes = 1000 }, "space", "no space")
    }

    // MARK: The text
    do {
        var a = update()
        for i in 0..<300 { a.add("[\(i)] step \(i) with a `tick` and an emoji \u{1F680}\u{1F1EC}\u{1F1E7}") }
        var other = update(); other.id = UUID(); other.startedAt = start - 3600; other.outcome = .interrupted
        let text = report(a, [a, other])
        let lines = text.components(separatedBy: "\n")
        t.check(text.utf16.count <= 1900, "report: fits one Discord message", "\(text.utf16.count)")
        t.check(text.hasPrefix("```\n") && text.hasSuffix("\n```") && !text.dropFirst(4).dropLast(4).contains("`"), "report: one unbroken code block")
        t.check(lines[2].hasPrefix("RESULT: Failed while installing") && lines[3].hasPrefix("FITS: ") && lines[4].hasPrefix("UPDATE: 1.0 (1) > 1.1 (2), same team, same App ID, same certificate, same profile")
                && lines[5].hasPrefix("PHONE: iPhone17,2, iOS 27.0.1, FastSign 1.2 (10)"), "report: the answer comes first", text)
        t.check(text.contains("TRIES: 1 more in 7 days") && text.contains("step 299"), "report: earlier tries and the last steps", text)
        var blind = update()
        blind.replacing = false; blind.old = .init(present: false); blind.new.kind = "adHoc"
        t.check(report(blind).contains("UPDATE: can't tell") && report(blind).contains("Developer Mode not known"), "report: says what it can't see", report(blind))
        a.new.teamID = "ZZ99ZZ99ZZ"; a.old.appID = nil
        t.check(report(a).contains("DIFFERENT team, App ID not recorded"), "report: different and unknown are said apart")
        a.name = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", count: 400); a.message = String(repeating: "long ", count: 900)
        a.bundleID = String(repeating: "b.", count: 500)
        t.check(report(a).utf16.count <= 1900, "report: still fits with absurd names", "\(report(a).utf16.count)")
        t.check(AttemptReport.when(other, now: other.startedAt, timeZone: TimeZone(identifier: "UTC")!).contains(":")
                && AttemptReport.when(other, now: start).hasSuffix(", didn't finish"), "report: the Settings line")
    }

    // MARK: Nothing private
    do {
        let udid = "00008110-001A2B3C4D5E6F70", old = "0123456789abcdef0123456789abcdef01234567"
        let scrubber = LogScrubber(salt: salt, ids: [team, team + ".com.example.notes"], names: ["Jane Appleseed", "Appleseed Ltd"])
        var a = update()
        for line in ["Certificate: team \(team), \(team).com.example.notes", "iPhone Distribution: Jane Appleseed (\(team))",
                     "signed by appleseed ltd", "at /private/var/mobile/Containers/Data/Application/ABC/tmp/My App.app/x",
                     "file:///private/var/secret.ipa", "https://user:pass@cdn.example.com/get/app.ipa?token=hunter2",
                     "device \(udid) and \(old)", "mail jane@example.com", "App Group a -> b, shared with com.other.app: the profile has no free group.",
                     "team QW12ER34TY"] { a.add(scrubber.scrub(line)) }
        let text = report(a) + a.lines.joined(separator: "\n")
        for secret in [team, "Appleseed", "appleseed", "/private", "mobile", "secret", "hunter2", "pass@", "/get/", udid, old, "jane@", "com.other.app",
                       "QW12ER34TY", String(repeating: "a", count: 24), "11111111-2222"] {
            t.check(!text.contains(secret), "private: \(secret.prefix(14)) never appears", text)
        }
        t.check(text.contains("https://cdn.example.com") && text.contains("com.example.notes"), "private: the host and the app's own ID stay")
        t.check(scrubber.scrub("Signed MyNotes 1.1 (2) as com.example.notes, 58 MB") == "Signed MyNotes 1.1 (2) as com.example.notes, 58 MB", "private: ordinary lines are untouched")
        t.check(scrubber.tag(team) == scrubber.tag(team) && scrubber.tag(team) != scrubber.tag("ZZ99ZZ99ZZ")
                && scrubber.tag(team) != LogScrubber(salt: "other").tag(team), "private: tags match on one phone only")
        t.check(InstallAttempt.wholeAppID(profile: "T.*", team: "T", bundleID: "a.b") == "T.a.b" && InstallAttempt.wholeAppID(profile: "T.x", team: "T", bundleID: "a.b") == "T.x",
                "App ID: a wildcard takes the bundle ID, an explicit one keeps its own")
        t.check(InstallAttempt.wholeAppID(profile: "T.com.*", team: "T", bundleID: "com.a.b") == "T.com.a.b"
                && InstallAttempt.wholeAppID(profile: "T.com.*", team: "T", bundleID: "app.a.b") == "T.com.app.a.b",
                "App ID: a wildcard for some IDs is never signed outside")
    }

    // MARK: Held updates
    do {
        t.check(HoldWatch.possible(replacing: true, installedTeam: team, signingTeam: team, iOS: "27.0.1"), "hold: an update on iOS 27")
        t.check(HoldWatch.possible(replacing: true, installedTeam: nil, signingTeam: team, iOS: "26.0"), "hold: team not known")
        t.check(!HoldWatch.possible(replacing: false, installedTeam: nil, signingTeam: team, iOS: "27.0"), "hold: never a first install")
        t.check(!HoldWatch.possible(replacing: true, installedTeam: team, signingTeam: team, iOS: "18.6"), "hold: iOS before 26 closes the app itself")
        t.check(!HoldWatch.possible(replacing: true, installedTeam: "ZZ99ZZ99ZZ", signingTeam: team, iOS: "27.0"), "hold: another team's copy is a refusal, not a hold")
        t.check(QueueWatch.judge(elapsed: 7) == .starting && QueueWatch.judge(elapsed: 8) == .queued && QueueWatch.judge(elapsed: 600) == .queued
                && QueueWatch.judge(elapsed: 601) == .gaveUp, "queue: iOS gets ten minutes to start fetching")
        var waited = InstallAttempt()
        waited.outcome = .failed; waited.stage = .copying
        t.check(AttemptReport.fits(waited).contains("kept it waiting"), "report: asked for the size only")
        waited.lastByteAt = Date()
        t.check(AttemptReport.fits(waited).contains("part way"), "report: stopped part way")
        var h = HoldWatch(possible: true, bytes: 0)
        t.check(!h.isHeld(elapsed: 7, progress: nil) && h.isHeld(elapsed: 8, progress: nil), "hold: eight still seconds")
        t.check(!h.isHeld(elapsed: 9, progress: 0.4) && !h.isHeld(elapsed: 16, progress: 0.4) && h.isHeld(elapsed: 17, progress: 0.4), "hold: movement starts the wait again")
        var big = HoldWatch(possible: true, bytes: 2_000_000_000)
        t.check(!big.isHeld(elapsed: 20, progress: nil) && big.isHeld(elapsed: 28, progress: nil), "hold: big apps get longer")
        t.check(InstallWatch.updateLimit(bytes: 0) == 420, "hold: seven minutes for an update")
        var f = InstallDiagnosis.Facts(moment: .tooLong, signingTeam: team, installedTeam: team, replacing: true, kind: .adHoc, held: true, appName: "MyNotes")
        let v = InstallDiagnosis.verdict(f)
        t.check(v.cause == .updateHeld && v.action == "Close MyNotes in the app switcher, then Try Again", "diagnosis: a held update asks to close the app", v.action)
        f.held = false; f.developerModeOn = true
        t.check(!InstallDiagnosis.verdict(f).action.contains("agreement"), "diagnosis: an update is never blamed on the certificate's agreement")
        f.installedAppID = team + ".a"; f.signingAppID = team + ".b"
        t.check(InstallDiagnosis.verdict(f).cause == .otherAppID, "diagnosis: another App ID")
        f.replacing = false
        t.check(InstallDiagnosis.verdict(f).cause == .unexplained, "diagnosis: an App ID only matters when replacing")
    }
}
