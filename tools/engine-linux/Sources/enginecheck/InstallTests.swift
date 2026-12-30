import Foundation

// Why an install failed, which entitlements we leave out, and fixing the title. Called from runTests.

func runInstallTests(_ t: TestRun, work: URL) throws {
    // MARK: The install title is never empty.
    t.check(InstallTitle.pick(["", "  ", nil, "Name"]) == "Name", "title: empty and blank candidates are skipped")
    t.check(InstallTitle.fromInfo(["CFBundleDisplayName": "", "CFBundleName": "", "CFBundleExecutable": "Exe"]) == "Exe",
            "title: DisplayName, Name, then Executable")
    t.check(InstallTitle.fromInfo(["CFBundleDisplayName": " \n", "CFBundleName": "Syn"]) == "Syn", "title: whitespace display name skipped")
    t.check(InstallTitle.fromInfo(["CFBundleDisplayName": "Shown", "CFBundleName": "Syn"]) == "Shown", "title: display name wins when set")
    t.check(InstallTitle.fromInfo(["CFBundleIdentifier": "com.example.Foo"]) == "Foo", "title: last resort: the bundle ID's last part")
    t.check(InstallTitle.pick([nil, ""]) == "App", "title: nothing at all: App")
    t.check(InstallTitle.fromInfo(["CFBundleName": "Syn"], preferred: "  ") == "Syn", "title: a blank catalogue title falls through")
    t.check(InstallTitle.fromInfo(["CFBundleName": "Syn"], preferred: " Mine ") == "Mine", "title: the caller's title wins, trimmed")

    do {
        let app = work.appendingPathComponent("a16/Syn.app")
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn", "CFBundleExecutable": "Syn", "CFBundleName": "Syn",
                        "CFBundleDisplayName": "  "], app.appendingPathComponent("Info.plist"), .binary)
        var plan = SigningPlan(finalBundleID: "com.fastsign.syn")
        plan.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.syn", entitlements: [:])]
        let log = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: plan, checkScheme: nil)
        let (got, _) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(got["CFBundleDisplayName"] == nil && got["CFBundleName"] as? String == "Syn",
                "title: a blank CFBundleDisplayName is removed from the signed app", "\(got)")
        t.check(log.contains { $0.contains("empty CFBundleDisplayName") }, "title: and logged", "\(log)")
    }

    // MARK: Entitlement install blocklist.
    func profile(_ ents: [String: Any]) throws -> ProvisioningProfile {
        var e = ents
        e["application-identifier"] = "TEAM123456.*"
        let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements": e]
        return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
    }
    let media = "com.apple.developer.media-device-discovery-extension"
    do {
        let original: [String: Any] = [media: true, "com.apple.developer.siri": true]
        var log: [String] = []
        let bare = try profile([:])
        let e = EntitlementPlanner.entitlements(for: "com.x.app", original: original, profile: bare, groupMap: [:], log: &log, label: "the app")
        t.check(e[media] == nil, "blocklist: media device discovery stripped when the profile doesn't grant it")
        t.check(log.contains { $0.contains("removed \(media)") && $0.contains("Feather #481") }, "blocklist: named in the log with its source", "\(log)")
        t.check(log.contains { $0.contains("dropped com.apple.developer.siri") }, "blocklist: other ungranted keys keep the plain line")
        var plan = SigningPlan(finalBundleID: "com.x.app")
        plan.bundles = [.init(relativePath: "/", originalID: "com.x.app", finalID: "com.x.app", entitlements: e)]
        t.check(EntitlementPlanner.riskyKept(plan).isEmpty, "blocklist: nothing risky left after stripping")

        var log2: [String] = []
        let granting = try profile([media: true])
        let kept = EntitlementPlanner.entitlements(for: "com.x.app", original: original, profile: granting, groupMap: [:], log: &log2, label: "the app")
        t.check(kept[media] as? Bool == true, "blocklist: kept when the profile grants it")
        plan.bundles = [.init(relativePath: "/", originalID: "com.x.app", finalID: "com.x.app", entitlements: kept)]
        t.check(EntitlementPlanner.riskyKept(plan) == [media], "blocklist: a granted blocklisted key is flagged for the diagnosis")
        for (k, _) in EntitlementPlanner.installBlocklist {
            t.check(!EntitlementPlanner.managed.contains(k), "blocklist: \(k) isn't one FastSign sets itself")
        }
    }

    // MARK: InstallWatch.
    do {
        typealias Tick = InstallWatch.Tick
        var w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        t.check(w.step(Tick(elapsed: 1, schemeAnswers: true)) == .installed("check scheme answers"), "watch: the check scheme answering is proof")

        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        t.check(w.step(Tick(elapsed: 1, proxyShowsNewBuild: true)) == .waiting, "watch: an unreliable proxy isn't trusted")
        w = InstallWatch(hasScheme: false, proxyReliable: true, limit: 120, workingLimit: 600)
        t.check(w.step(Tick(elapsed: 1, proxyShowsNewBuild: true)) == .installed("new build installed"), "watch: a working proxy is")

        w = InstallWatch(hasScheme: false, proxyReliable: false, limit: 120, workingLimit: 600)
        t.check(w.step(Tick(elapsed: 3)) == .waiting && w.step(Tick(elapsed: 6)) == .assumed,
                "watch: nothing to confirm with: assume after 5 s")

        // Progress appears, vanishes, the app never answers: refused after the grace.
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        _ = w.step(Tick(elapsed: 1, progress: 0.3))
        _ = w.step(Tick(elapsed: 2, progress: 0.66))
        var v = w.step(Tick(elapsed: 3))
        t.check(v == .waiting, "watch: progress just ended: wait", "\(v)")
        v = w.step(Tick(elapsed: 14))
        t.check(v == .waiting, "watch: 11 s after: still waiting", "\(v)")
        v = w.step(Tick(elapsed: 15))
        if case .refused = v { t.check(true, "watch: 12 s with no progress and no app: refused") } else { t.check(false, "watch: 12 s with no progress and no app: refused", "\(v)") }

        // iOS 27: progress stops at 62-72% and vanishes on success too; the scheme answering wins.
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        _ = w.step(Tick(elapsed: 1, progress: 0.62))
        _ = w.step(Tick(elapsed: 2))
        t.check(w.step(Tick(elapsed: 8, schemeAnswers: true)) == .installed("check scheme answers"), "watch: vanished progress then the app lands: installed")

        // Progress comes back after a gap (iOS reports in bursts): not refused.
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        _ = w.step(Tick(elapsed: 1, progress: 0.2))
        _ = w.step(Tick(elapsed: 2))
        _ = w.step(Tick(elapsed: 10, progress: 0.4))
        t.check(w.step(Tick(elapsed: 20)) == .waiting, "watch: a gap in progress resets the grace")

        // The user looked away; no progress API on this iOS: never called refused, only timed out.
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        t.check(w.step(Tick(elapsed: 40, sinceActiveAgain: 30)) == .waiting, "watch: no progress API: leaving and coming back isn't a refusal")
        t.check(w.step(Tick(elapsed: 121, sinceActiveAgain: 111)) == .timedOut, "watch: then the time limit")

        // iOS's alert made FastSign inactive; back with nothing installing.
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        _ = w.step(Tick(elapsed: 1, progress: 0.5))
        v = w.step(Tick(elapsed: 3, sinceActiveAgain: 8))
        if case .refused = v { t.check(true, "watch: back from iOS's alert, nothing installing: refused") } else { t.check(false, "watch: back from iOS's alert, nothing installing: refused", "\(v)") }
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: 120, workingLimit: 600)
        _ = w.step(Tick(elapsed: 1, progress: 0.5))
        t.check(w.step(Tick(elapsed: 3, progress: 0.6, sinceActiveAgain: 9)) == .waiting, "watch: back and still installing: wait")

        t.check(InstallWatch.limit(bytes: 1_000_000_000) == 300 && InstallWatch.limit(bytes: 0) == 120, "watch: limit 2 min + 3 per GB")

        // A 2.04 GB app on an iPhone 15: iOS sat on 62% past three minutes, then it landed.
        let big: Int64 = 2_040_000_000
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: InstallWatch.limit(bytes: big),
                         workingLimit: InstallWatch.workingLimit(bytes: big))
        t.check(w.step(Tick(elapsed: 183, progress: 0.62)) == .waiting && w.step(Tick(elapsed: 900, progress: 0.62)) == .waiting,
                "watch: never gives up while iOS is still installing")
        t.check(w.step(Tick(elapsed: 901, schemeAnswers: true)) == .installed("check scheme answers"), "watch: and then it lands")
        _ = w.step(Tick(elapsed: 902, progress: 0.62))
        t.check(w.step(Tick(elapsed: 1825, progress: 0.62)) == .timedOut, "watch: a stuck one ends in the end")
        w = InstallWatch(hasScheme: true, proxyReliable: false, limit: InstallWatch.limit(bytes: big),
                         workingLimit: InstallWatch.workingLimit(bytes: big))
        t.check(w.step(Tick(elapsed: 480)) == .waiting && w.step(Tick(elapsed: 490)) == .timedOut, "watch: silent iOS: eight minutes for 2 GB")

        var slow = InstallDiagnosis.Facts(moment: .tooLong, copyMayBeHidden: true, kind: .adHoc, stillInstalling: true, appName: "Notes")
        t.check(InstallDiagnosis.verdict(slow).cause == .stillInstalling && !InstallDiagnosis.verdict(slow).action.contains("delete"),
                "diagnosis: still installing never says to delete anything")
        slow.moment = .refused
        t.check(InstallDiagnosis.verdict(slow).cause == .unseenCopy, "diagnosis: a refusal is still a refusal")
    }

    // MARK: InstallDiagnosis.
    do {
        typealias F = InstallDiagnosis.Facts
        func top(_ f: F) -> InstallDiagnosis.Cause { InstallDiagnosis.verdict(f).cause }
        var f = F(moment: .refused, revoked: true, expired: true, deviceIncluded: false, signingTeam: "AAAAAAAAAA",
                  installedTeam: "BBBBBBBBBB", replacing: true, kind: .adHoc)
        t.check(top(f) == .revoked, "diagnosis: revoked beats everything")
        f.revoked = false
        t.check(top(f) == .expired, "diagnosis: then expired")
        f.expired = false
        t.check(top(f) == .deviceNotInProfile, "diagnosis: then this iPhone missing from the profile")
        f.deviceIncluded = nil
        t.check(top(f) == .otherTeam, "diagnosis: then another team's copy")
        let team = InstallDiagnosis.verdict(f)
        t.check(team.action == "Delete the old copy first; that clears its data", "diagnosis: other team: delete the old copy, data warning", team.action)
        f.installedTeam = "AAAAAAAAAA"
        f.developerModeOn = true
        t.check(top(f) == .unexplained, "diagnosis: same team, nothing known: unexplained")
        f.installedTeam = nil
        t.check(top(f) == .maybeOtherTeam, "diagnosis: a copy is there, its team unknown (iOS 27): say it may be in the way")
        f.replacing = false
        f.developerModeOn = false
        t.check(top(f) == .unexplained && InstallDiagnosis.logLines(InstallDiagnosis.verdict(f)).last == "Also possible: developerMode",
                "diagnosis: Developer Mode without proof is only in the log")
        f.copyMayBeHidden = true; f.appName = "Earn to Die 2"
        let hidden = InstallDiagnosis.verdict(f)
        t.check(hidden.cause == .unseenCopy && hidden.action == "If you already have Earn to Die 2, use the certificate it was installed with. Deleting it also works, but clears its data"
                && hidden.others.contains(.developerMode), "diagnosis: refused where iOS hides other apps: an unseen copy", hidden.action)
        f.usesCertificateID = true
        t.check(top(f) == .unexplained, "diagnosis: no unseen copy under the certificate's own ID")
        f.usesCertificateID = false; f.revoked = true
        t.check(top(f) == .revoked, "diagnosis: a certain cause beats an unseen copy")
        f.revoked = false; f.replacing = true
        t.check(top(f) == .maybeOtherTeam, "diagnosis: a seen copy isn't an unseen one")
        f.replacing = false; f.copyMayBeHidden = false
        f.kind = .enterprise
        t.check(top(f) == .unexplained, "diagnosis: enterprise never needs Developer Mode")
        f.freeBytes = 100_000_000
        f.appBytes = 500_000_000
        t.check(top(f) == .storage, "diagnosis: short of space for installd")
        let space = InstallDiagnosis.verdict(f)
        t.check(space.action.hasPrefix("Free up ") && space.action.contains("MB"), "diagnosis: storage names how much", space.action)
        f.freeBytes = 10_000_000_000
        f.riskyEntitlements = ["com.apple.developer.media-device-discovery-extension"]
        let ent = InstallDiagnosis.verdict(f)
        t.check(ent.cause == .entitlement && ent.reason.contains("media device discovery"), "blocklist: a granted risky entitlement is named", ent.reason)
        f.riskyEntitlements = []
        let unknown = InstallDiagnosis.verdict(f)
        t.check(unknown.cause == .unexplained && unknown.action.contains("developer.apple.com") && unknown.action.contains("agreement"),
                "diagnosis: unexplained refusal lists accepting Apple's agreement", unknown.action)

        // A conflict over the certificate's ID. Only if you're installing with that ID and another copy already has it.
        var idFacts = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "AAAAAAAAAA",
                        replacing: true, kind: .adHoc, developerModeOn: true, usesCertificateID: true)
        let idConflict = InstallDiagnosis.verdict(idFacts)
        t.check(idConflict.cause == .certificateIDInUse
                && idConflict.action == "Turn off Use certificate ID to install alongside it",
                "certificate ID: same-team copy with the explicit ID gives contextual guidance",
                "\(idConflict.cause) \(idConflict.action)")
        t.check(!idConflict.reason.contains("\u{2014}") && idConflict.reason.hasSuffix("."),
                "certificate ID: conflict copy is plain and one sentence", idConflict.reason)

        idFacts.replacing = false
        idFacts.installedTeam = nil
        let noEvidence = InstallDiagnosis.verdict(idFacts)
        t.check(noEvidence.cause == .unexplained && !noEvidence.action.contains("certificate ID"),
                "certificate ID: no copy evidence never blames the ID", noEvidence.action)

        idFacts.replacing = true
        idFacts.installedTeam = "AAAAAAAAAA"
        idFacts.usesCertificateID = false
        let ordinary = InstallDiagnosis.verdict(idFacts)
        t.check(ordinary.cause == .unexplained && !ordinary.action.contains("certificate ID"),
                "certificate ID: ordinary install without the toggle never suggests it")

        let otherTeamID = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "BBBBBBBBBB",
                            replacing: true, kind: .adHoc, developerModeOn: true, usesCertificateID: true)
        let otherTeam = InstallDiagnosis.verdict(otherTeamID)
        t.check(otherTeam.cause == .otherTeam && otherTeam.action.contains("Turn off Use certificate ID")
                && otherTeam.action.contains("that clears its data"),
                "certificate ID: another team's copy keeps its specific diagnosis and adds the ID option",
                otherTeam.action)

        let unknownTeamID = F(moment: .refused, signingTeam: "AAAAAAAAAA", replacing: true, usesCertificateID: true)
        let unknownTeam = InstallDiagnosis.verdict(unknownTeamID)
        t.check(unknownTeam.cause == .maybeOtherTeam
                && unknownTeam.action == "Turn off Use certificate ID to install alongside it",
                "certificate ID: a copy with unknown team gets the ID option", unknownTeam.action)

        var specific = F(moment: .refused, revoked: true, expired: true, deviceIncluded: false,
                         signingTeam: "AAAAAAAAAA", installedTeam: "AAAAAAAAAA", replacing: true,
                         kind: .adHoc, freeBytes: 1_000_000, appBytes: 1_000_000_000,
                         riskyEntitlements: ["com.apple.developer.media-device-discovery-extension"],
                         usesCertificateID: true)
        t.check(top(specific) == .revoked, "certificate ID: revoked stays specific")
        specific.revoked = false
        t.check(top(specific) == .expired, "certificate ID: expired stays specific")
        specific.expired = false
        t.check(top(specific) == .deviceNotInProfile, "certificate ID: device not in profile stays specific")
        specific.deviceIncluded = nil
        t.check(top(specific) == .storage, "certificate ID: storage stays specific")
        specific.freeBytes = 20_000_000_000
        t.check(top(specific) == .entitlement, "certificate ID: entitlement stays specific")
        specific.riskyEntitlements = []
        specific.developerModeOn = false
        t.check(top(specific) != .developerMode, "certificate ID: Developer Mode is never the headline")

        var notFetchedID = F(moment: .notFetched, installedTeam: "AAAAAAAAAA", replacing: true,
                             iOS: "27.0", usesCertificateID: true)
        t.check(top(notFetchedID) == .iOS270, "certificate ID: never fetched keeps the iOS note")
        notFetchedID.iOS = "26.4"
        t.check(top(notFetchedID) == .unexplained, "certificate ID: never fetched never blames the ID")

        var n = F(moment: .notFetched, iOS: "27.0.1")
        t.check(top(n) == .iOS270, "diagnosis: 27.0, never fetched: the sandbox hand-off note")
        n.iOS = "27.2"
        t.check(top(n) == .iOS272, "diagnosis: 27.2, never fetched: try again note")
        n.iOS = "27.3.1"
        t.check(top(n) == .iOS272, "diagnosis: later 27.x keeps the try again note")
        n.iOS = "26.4"
        t.check(top(n) == .unexplained, "diagnosis: 26.4: no version note")
        n.revoked = true
        t.check(top(n) == .unexplained, "diagnosis: never fetched: revocation can't be why (iOS checks after fetching)")

        // Copy rules: one sentence, never a code, no em dashes.
        var all: [InstallDiagnosis.Verdict] = []
        for c in InstallDiagnosis.Cause.allCases {
            let (title, reason, action) = InstallDiagnosis.copy(c, F(moment: .refused, freeBytes: 0, appBytes: 1_000_000,
                                                                       riskyEntitlements: ["x.y.z"]))
            all.append(.init(cause: c, title: title, reason: reason, action: action, others: []))
        }
        for v in all {
            let text = v.title + " " + v.reason + " " + v.action
            t.check(!text.contains("\u{2014}") && !text.contains("0x") && !text.lowercased().contains("error"),
                    "copy \(v.cause.rawValue): no em dash, code or 'error'", text)
            t.check(v.reason.hasSuffix(".") && v.reason.filter { $0 == "." }.count == 1 + (v.reason.contains("27.") ? 1 : 0),
                    "copy \(v.cause.rawValue): reason is one sentence", v.reason)
            t.check(!v.action.hasSuffix("."), "copy \(v.cause.rawValue): action has no full stop (the screen adds one)", v.action)
        }
        let lines = InstallDiagnosis.logLines(InstallDiagnosis.verdict(F(moment: .refused, revoked: true, deviceIncluded: false)))
        t.check(lines.first == "Most likely: revoked" && lines.last?.contains("deviceNotInProfile") == true, "diagnosis: log keeps the runners-up", "\(lines)")
    }

    // MARK: Download failures without codes.
    for code in [404, 403, 429, 503, 418] {
        let c = DownloadCopy.http(code)
        t.check(!c.reason.contains(String(code)) && !c.action.contains(String(code)), "download \(code): no code on screen", c.reason)
    }
}
