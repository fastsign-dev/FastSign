import Foundation

// FastSign updating itself: what it decides, and the Info.plist of a made-up app.

func runSelfUpdateTests(_ t: TestRun, work: URL) throws {
    typealias V = SelfUpdate.Version
    let running = "app.topaz2298.ocelot606"
    let target = SelfUpdate.Target(bundleID: running, running: V(short: "1.0", build: "1"), teamID: "TEAM123456",
                                   applicationIdentifier: "TEAM123456." + running,
                                   keychainGroups: ["TEAM123456." + running], appGroups: [])

    // MARK: Versions
    t.check(SelfUpdate.order(V(short: "1.0", build: "2"), against: V(short: "1.0", build: "1")) == .newer, "self-update order: a higher build is newer")
    t.check(SelfUpdate.order(V(short: "1.1", build: "1"), against: V(short: "1.0.9", build: "40")) == .newer, "self-update order: the marketing version wins over the build")
    t.check(SelfUpdate.order(V(short: "1.0", build: "1"), against: V(short: "1.0.0", build: "1")) == .same, "self-update order: 1.0 equals 1.0.0")
    t.check(SelfUpdate.order(V(short: "1.0", build: "9"), against: V(short: "1.0", build: "10")) == .older, "self-update order: build numbers compare as numbers")
    t.check(SelfUpdate.order(V(short: "1.0", build: "1.2"), against: V(short: "1.0", build: "1.10")) == .older, "self-update order: dotted builds too")
    t.check(V(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "7"]) == V(short: "1.2", build: "7"), "self-update: version from Info.plist")
    t.check(V(info: ["CFBundleVersion": "7"]) == V(short: "7", build: "7"), "self-update version: build alone stands in")
    t.check(V(info: [:]) == nil, "self-update version: none without either key")
    t.check(V(short: "1.2", build: "7").description == "1.2 (7)" && V(short: "3", build: "3").description == "3", "self-update: version shown as 1.2 (7)")

    // MARK: Is it FastSign, and newer?
    let fsInfo: [String: Any] = [
        "CFBundleExecutable": "FastSign", "CFBundleIdentifier": "dev.fastsign.app",
        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "2",
        "CFBundleURLTypes": [["CFBundleURLName": "dev.fastsign", "CFBundleURLSchemes": ["fastsign"]]],
        "LSApplicationQueriesSchemes": SelfUpdate.checkSchemes,
        "BGTaskSchedulerPermittedIdentifiers": ["dev.fastsign.app.install.*"],
    ]
    t.check(SelfUpdate.isFastSign(fsInfo), "self-update: FastSign's Info.plist is recognised")
    t.check(!SelfUpdate.isFastSign(["CFBundleExecutable": "YouTube", "CFBundleURLTypes": [["CFBundleURLSchemes": ["fastsign"]]]]),
            "self-update: another executable isn't FastSign, whatever its schemes")
    t.check(!SelfUpdate.isFastSign(["CFBundleExecutable": "FastSign"]), "self-update: an executable named FastSign with no FastSign keys isn't enough")
    t.check(SelfUpdate.refusal(info: fsInfo, target: target) == nil, "self-update: a newer FastSign goes ahead")
    t.check(SelfUpdate.refusal(info: ["CFBundleExecutable": "YouTube"], target: target)?.title == "That isn't FastSign", "self-update: another app is refused")
    var same = fsInfo; same["CFBundleVersion"] = "1"
    t.check(SelfUpdate.refusal(info: same, target: target)?.title == "Already up to date", "self-update: the same version is refused")
    var allow = target; allow.allowSameVersion = true
    t.check(SelfUpdate.refusal(info: same, target: allow) == nil, "self-update: the same version goes ahead with -FSSelfUpdateAllowSame")
    var older = fsInfo; older["CFBundleShortVersionString"] = "0.9"; older["CFBundleVersion"] = "50"
    let r = SelfUpdate.refusal(info: older, target: allow)
    t.check(r?.title == "That's an older FastSign" && r?.reason.contains("0.9 (50)") == true && r?.reason.contains("1.0 (1)") == true,
            "self-update: an older FastSign is refused, with both versions", "\(String(describing: r))")
    var opened = target; opened.anyVersion = true
    t.check([same, older, fsInfo].allSatisfy { SelfUpdate.refusal(info: $0, target: opened) == nil }, "self-update: a FastSign you opened goes in, whichever version")
    t.check(SelfUpdate.refusal(info: ["CFBundleExecutable": "YouTube"], target: opened)?.title == "That isn't FastSign", "self-update: another app still doesn't")
    t.check(SelfUpdate.isOwn("dev.FastSign.app", runningID: running, taken: false) && SelfUpdate.isOwn(running.uppercased(), runningID: running, taken: true),
            "self-update: an opened FastSign has our built ID or the one that's running")
    t.check(!SelfUpdate.isOwn("dev.fastsign.app", runningID: running, taken: true) && !SelfUpdate.isOwn("com.google.ios.youtube", runningID: running, taken: false),
            "self-update: a copy in Library and other apps aren't this one")

    // MARK: Options
    var remembered = SignOptions()
    remembered.displayName = "Mine"; remembered.version = "9.9"; remembered.iconID = "x"; remembered.keepURLSchemes = false
    remembered.secondCopy = true; remembered.removeExtensions = ["Share"]; remembered.expectedSHA256 = String(repeating: "a", count: 64)
    let o = SelfUpdate.signOptions(remembered, target: target)
    t.check(o.bundleID == running && o.keepURLSchemes && o.displayName == nil && o.version == nil && o.iconID == nil
            && !o.secondCopy && o.removeExtensions.isEmpty && o.expectedSHA256 == remembered.expectedSHA256,
            "self-update: self-update signs as the running bundle ID with nothing customised, hash kept", "\(o)")

    // MARK: retarget (BGTask identifiers)
    t.check(SelfUpdate.retarget("dev.fastsign.app.install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "self-update BGTask: built prefix swapped")
    t.check(SelfUpdate.retarget("app.prev.id.install.*", to: running, from: ["app.prev.id", "dev.fastsign.app"]) == running + ".install.*", "self-update BGTask: the IPA's own prefix swapped")
    t.check(SelfUpdate.retarget("x.y.z.install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "self-update BGTask: an unknown prefix keeps FastSign's .install. tail")
    t.check(SelfUpdate.retarget(running + ".install.*", to: running, from: ["dev.fastsign.app"]) == running + ".install.*", "self-update BGTask: already right stays")
    t.check(SelfUpdate.retarget("com.other.refresh", to: running, from: ["dev.fastsign.app"]) == "com.other.refresh", "self-update BGTask: unrelated IDs left alone")

    // MARK: rewriteInfo
    do {
        // Somebody signed it with zsign -b. The bundle ID changed but BGTask didn't, the check scheme's old, there's no
        // fastsign scheme, and only half of the checks are there.
        var info: [String: Any] = [
            "CFBundleExecutable": "FastSign", "CFBundleIdentifier": "app.prev.id",
            "BGTaskSchedulerPermittedIdentifiers": ["dev.fastsign.app.install.*"],
            "CFBundleURLTypes": [["CFBundleURLName": "dev.fastsign.check", "CFBundleURLSchemes": ["fsck03"]],
                                 ["CFBundleURLName": "other", "CFBundleURLSchemes": ["fsck05"]]],
            "LSApplicationQueriesSchemes": Array(SelfUpdate.checkSchemes.prefix(10)) + ["cydia"],
        ]
        let log = SelfUpdate.rewriteInfo(&info, target: target, originalID: "app.prev.id")
        t.check(info["CFBundleIdentifier"] as? String == running, "self-update rewrite: running bundle ID")
        t.check(info["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [running + ".install.*"], "self-update rewrite: BGTask under the running ID", "\(info)")
        let schemes = SelfUpdate.urlSchemes(info)
        t.check(schemes == ["fastsign"], "self-update rewrite: check scheme entries gone, fastsign:// added", "\(schemes)")
        let q = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        t.check(Set(SelfUpdate.checkSchemes).isSubset(of: Set(q)) && q.contains("cydia") && q.count == 21, "self-update rewrite: all 20 check queries, others kept", "\(q)")
        t.check(log.count == 5, "self-update rewrite: one log line per change", "\(log)")
        var again = info
        t.check(SelfUpdate.rewriteInfo(&again, target: target, originalID: running).isEmpty && NSDictionary(dictionary: again).isEqual(to: info),
                "self-update rewrite: a second pass changes nothing")
    }

    // MARK: The planner, pinning and InfoPlistEditor together on a fake FastSign.app
    do {
        let app = work.appendingPathComponent("e11/FastSign.app")
        try writePlist(fsInfo, app.appendingPathComponent("Info.plist"), .binary)
        func profile(_ appID: String, _ extra: [String: Any] = [:]) throws -> ProvisioningProfile {
            var e = extra
            e["application-identifier"] = "TEAM123456." + appID
            let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements": e]
            return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        }
        let wild = try profile("*", ["keychain-access-groups": ["TEAM123456.*"], "com.apple.security.application-groups": ["group.a"]])
        let opts = SelfUpdate.signOptions(SignOptions(), target: target)
        var plan = EntitlementPlanner.plan(app: app, profile: wild, options: opts)
        var pinned = target
        pinned.keychainGroups = ["TEAM123456.shared", "TEAM123456." + running, "OTHERTEAM1.x", "TEAM123456.*"]
        pinned.appGroups = ["group.a", "group.b"]
        SelfUpdate.pinEntitlements(&plan, target: pinned, profile: wild)
        let main = plan.bundles.first { $0.relativePath == "/" }
        let kc = main?.entitlements["keychain-access-groups"] as? [String] ?? []
        t.check(kc == ["TEAM123456.shared", "TEAM123456." + running, "TEAM123456.*"], "self-update pin: running keychain groups exactly, in order, wildcard kept, other teams out", "\(kc)")
        // This happened on my iPhone: zsign signed FastSign with [TEAM.*, com.apple.token]. The update has to have the
        // same list.
        var dev = EntitlementPlanner.plan(app: app, profile: try profile(running, ["keychain-access-groups": ["TEAM123456.*", "com.apple.token"]]), options: opts)
        var devTarget = target; devTarget.keychainGroups = ["TEAM123456.*", "com.apple.token"]
        SelfUpdate.pinEntitlements(&dev, target: devTarget, profile: try profile(running, ["keychain-access-groups": ["TEAM123456.*", "com.apple.token"]]))
        let devKC = dev.bundles.first { $0.relativePath == "/" }?.entitlements["keychain-access-groups"] as? [String]
        t.check(devKC == ["TEAM123456.*", "com.apple.token"], "self-update pin: [TEAM.*, com.apple.token] signs as exactly that (certificate passwords stay readable)", "\(String(describing: devKC))")
        t.check(main?.entitlements["com.apple.security.application-groups"] as? [String] == ["group.a"], "self-update pin: granted App Groups kept",
                "\(String(describing: main?.entitlements))")
        t.check(plan.log.contains { $0.contains("can't keep keychain group OTHERTEAM1.x") } && plan.log.contains { $0.contains("can't keep App Group group.b") },
                "self-update pin: what can't be kept is logged", "\(plan.log)")
        t.check(main?.entitlements["application-identifier"] as? String == "TEAM123456." + running, "self-update plan: application-identifier under the running ID")
        let log = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: nil, selfUpdate: target)
        let (got, binary) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(got["CFBundleIdentifier"] as? String == running && binary, "self-update editor: running bundle ID, still binary", "\(got)")
        t.check(got["BGTaskSchedulerPermittedIdentifiers"] as? [String] == [running + ".install.*"], "self-update editor: BGTask re-prefixed", "\(got)")
        t.check(SelfUpdate.urlSchemes(got) == ["fastsign"], "self-update editor: fastsign:// kept and no check scheme added", "\(got)")
        t.check((got["LSApplicationQueriesSchemes"] as? [String])?.count == 20, "self-update editor: the 20 check queries kept")
        t.check(got["CFBundleShortVersionString"] as? String == "1.0" && got["CFBundleVersion"] as? String == "2", "self-update editor: the version is the update's own", "\(log)")

        // Feather uses the profile's application-identifier as it is, even with a *. The update has to match that.
        for (pattern, label) in [("com.*", "TEAM.com.*"), ("*", "TEAM.*")] {
            let literal = "TEAM123456." + pattern
            let theirs = try profile(pattern, ["keychain-access-groups": [literal, "com.apple.token"]])
            var installed = target; installed.applicationIdentifier = literal; installed.keychainGroups = [literal, "com.apple.token"]
            t.check(SelfUpdate.problems(target: installed, profileTeam: "TEAM123456", profileAppID: literal).isEmpty, "self-update: installed as \(label) by another signer, same certificate: fine")
            var p = EntitlementPlanner.plan(app: app, profile: theirs, options: opts)
            SelfUpdate.pinEntitlements(&p, target: installed, profile: theirs)
            let signed = p.bundles.first { $0.relativePath == "/" }?.entitlements ?? [:]
            t.check(signed["application-identifier"] as? String == literal && signed["keychain-access-groups"] as? [String] == [literal, "com.apple.token"],
                    "self-update pin: signed as \(label) again, keychain groups too", "\(signed)")
        }
        let com = try profile("com.*", ["keychain-access-groups": ["TEAM123456.com.*"]])
        var fitted = target; fitted.applicationIdentifier = "TEAM123456.com." + running
        t.check(SelfUpdate.problems(target: fitted, profileTeam: "TEAM123456", profileAppID: com.applicationIdentifier).isEmpty, "self-update: installed by FastSign with TEAM.com.*: fine")
        t.check(!SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: com.applicationIdentifier).isEmpty, "self-update: installed as an ID TEAM.com.* doesn't cover: still refused")

        // Pinning with nothing to pin leaves the plan alone.
        var bare = EntitlementPlanner.plan(app: app, profile: wild, options: opts)
        let before = bare.bundles.first?.entitlements["keychain-access-groups"] as? [String]
        var none = target; none.keychainGroups = []
        SelfUpdate.pinEntitlements(&bare, target: none, profile: wild)
        t.check(bare.bundles.first?.entitlements["keychain-access-groups"] as? [String] == before, "self-update pin: nothing signed, nothing changed")
    }

    // MARK: Will iOS take it?
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456.*").isEmpty, "self-update: same team, wildcard: fine")
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456." + running).isEmpty, "self-update: same team, explicit for this ID: fine")
    t.check(SelfUpdate.problems(target: target, profileTeam: "OTHER12345", profileAppID: "OTHER12345.*")
            == [.otherTeam(running: "TEAM123456", signing: "OTHER12345")], "self-update: another team is a problem (and only that one)")
    t.check(SelfUpdate.problems(target: target, profileTeam: "TEAM123456", profileAppID: "TEAM123456.com.else")
            == [.appID(running: "TEAM123456." + running, new: "TEAM123456.com.else")], "self-update: explicit profile for another ID: installd refuses")
    var unknown = target; unknown.teamID = nil; unknown.applicationIdentifier = nil
    t.check(SelfUpdate.problems(target: unknown, profileTeam: "OTHER12345", profileAppID: "OTHER12345.*").isEmpty, "self-update: nothing known about the running copy: no claim")
    t.check(SelfUpdate.Problem.otherTeam(running: "A", signing: "B").reason.contains("your certificates and Library go"), "self-update: the team warning says what deleting costs")

    // MARK: Which certificate
    typealias C = SelfUpdate.Candidate
    let certs = [C(id: "aa", profileUUID: "p1", usable: true), C(id: "bb", profileUUID: "p2", usable: true), C(id: "cc", profileUUID: "p3", usable: true)]
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["BB", "cc"], ownProfileUUID: "p3", activeID: "aa")! == ("cc", .installedWith),
            "self-update pick: the one FastSign is signed with, profile UUID breaking a tie")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["bb", "cc"], ownProfileUUID: nil, activeID: "aa")! == ("bb", .installedWith),
            "self-update pick: first signer when the profile is unknown")
    // Two profiles for the same certificate, and neither is the one FastSign has. Take the one iOS would accept.
    let pair = [C(id: "bb.1", profileUUID: "p8", usable: true, fits: false), C(id: "bb", profileUUID: "p9", usable: true)]
    t.check(SelfUpdate.pickCertificate(pair, signerIDs: ["BB"], ownProfileUUID: "gone", activeID: "bb.1")! == ("bb", .installedWith),
            "self-update pick: of two profiles for the signer, the one that fits")
    t.check(SelfUpdate.pickCertificate(pair, signerIDs: ["bb"], ownProfileUUID: "p8", activeID: "bb")! == ("bb.1", .installedWith),
            "self-update pick: a second profile's certificate is still the signer")
    var dead = certs; dead[1].usable = false
    t.check(SelfUpdate.pickCertificate(dead, signerIDs: ["bb"], ownProfileUUID: "p2", activeID: "aa")! == ("aa", .active),
            "self-update pick: an expired or revoked signer falls back to the active one")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: ["zz"], ownProfileUUID: nil, activeID: "bb")! == ("bb", .active), "self-update pick: not one of yours: active")
    t.check(SelfUpdate.pickCertificate(certs, signerIDs: [], ownProfileUUID: nil, activeID: "gone")! == ("aa", .active), "self-update pick: no active: the first")
    t.check(SelfUpdate.pickCertificate([], signerIDs: ["aa"], ownProfileUUID: nil, activeID: nil) == nil, "self-update pick: no certificates: none")

    // MARK: Pending record and the next launch
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let p = SelfUpdate.Pending(bundleID: running, from: V(short: "1.0", build: "1"), to: V(short: "1.0", build: "2"),
                               startedAt: now.addingTimeInterval(-60), stage: .handedOff, log: ["a"])
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: running, now: now) == .updated(V(short: "1.0", build: "2")), "self-update: relaunch on the new build: updated")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "1"), bundleID: running, now: now) == .notApplied(V(short: "1.0", build: "1")), "self-update: relaunch on the old build: not applied")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.1", build: "1"), bundleID: running, now: now) == .stale, "self-update: something newer since: say nothing")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: "other", now: now) == .stale, "self-update: another bundle ID: say nothing")
    t.check(SelfUpdate.outcome(p, running: V(short: "1.0", build: "2"), bundleID: running, now: now.addingTimeInterval(SelfUpdate.pendingLifetime)) == .stale,
            "self-update: a day old: say nothing")
    t.check(SelfUpdate.notice(.updated(V(short: "1.2", build: "7")))?.message == "Now on 1.2 (7). Your certificates and apps are still here.", "self-update notice: updated")
    var again = p; again.to = again.from; again.stage = .prompt
    t.check(SelfUpdate.outcome(again, running: again.from, bundleID: running, now: now) == .stale, "self-update: the same version, closed at the prompt: say nothing")
    again.stage = .handedOff
    t.check(SelfUpdate.outcome(again, running: again.from, bundleID: running, now: now) == .updated(again.from), "self-update: the same version, handed over: updated")
    again.copyID = "a 1"
    t.check(SelfUpdate.outcome(again, running: again.from, bundleID: running, copyID: "a 1", now: now) == .notApplied(again.from), "self-update: the same version from the same files: not applied")
    t.check(SelfUpdate.outcome(again, running: again.from, bundleID: running, copyID: "b 2", now: now) == .updated(again.from), "self-update: the same version from new files: updated")
    var down = p; down.to = V(short: "0.9", build: "1")
    t.check(SelfUpdate.outcome(down, running: down.to, bundleID: running, now: now) == .updated(down.to), "self-update: an older one you opened isn't Return to Stable")
    t.check(SelfUpdate.notice(.notApplied(V(short: "1.0", build: "1")))?.title == "FastSign wasn't updated", "self-update notice: not applied")
    t.check(SelfUpdate.notice(.stale) == nil, "self-update notice: stale says nothing")
    do {
        let store = SelfUpdate.PendingStore(url: work.appendingPathComponent("e11/state/self-update.json"))
        t.check(store.load() == nil, "self-update store: nothing saved yet")
        var big = p
        big.log = (0..<400).map(String.init)
        try store.save(big)
        let back = store.load()
        t.check(back?.from == p.from && back?.to == p.to && back?.stage == .handedOff && back?.startedAt == p.startedAt,
                "self-update store: round trip", "\(String(describing: back))")
        t.check(back?.log.count == 300 && back?.log.first == "100", "self-update store: the log keeps its last 300 lines")
        store.clear()
        t.check(store.load() == nil, "self-update store: cleared")
    }

    // MARK: Hand-off
    t.check([17, 18].allSatisfy { !SelfUpdate.updatesItself(iOSMajor: $0) } && [26, 27, 28].allSatisfy { SelfUpdate.updatesItself(iOSMajor: $0) },
            "self-update: before iOS 26 the update comes from the website")
    let h = SelfUpdate.HandOff.standard(iOSMajor: 26)
    t.check(h.action == .suspendThenExit && h.settle == 1.5 && h.exitDelay == 1, "self-update: hand-off default: suspend, then exit")
    let o2 = h.overridden(action: "EXIT", settle: 4, exitDelay: nil)
    t.check(o2.action == .exit && o2.settle == 4 && o2.exitDelay == 1, "self-update: hand-off overrides apply")
    t.check(h.overridden(action: "nonsense", settle: -1, exitDelay: 500) == h, "self-update: hand-off: bad overrides ignored")

    // MARK: Sources
    let feed = URL(string: "https://example.invalid/fastsign/latest.json")!
    let j = Data(#"{"version":"1.2","build":7,"url":"FastSign-1.2.ipa","size":1234,"sha256":"\#(String(repeating: "AB", count: 32))"}"#.utf8)
    let offer = SelfUpdate.parseFeed(j, feedURL: feed)
    t.check(offer?.version == V(short: "1.2", build: "7") && offer?.location == .remote(URL(string: "https://example.invalid/fastsign/FastSign-1.2.ipa")!)
            && offer?.sizeBytes == 1234 && offer?.sha256 == String(repeating: "ab", count: 32), "self-update feed: relative link, numeric build, hash lower-cased",
            "\(String(describing: offer))")
    let plain = Data(#"{"version":"1.2","url":"http://192.168.1.5/F.ipa","sha256":"nope"}"#.utf8)
    t.check(SelfUpdate.parseFeed(plain, feedURL: feed) == nil, "self-update feed: http refused")
    t.check(SelfUpdate.parseFeed(plain, feedURL: feed, allowHTTP: true)?.sha256 == nil, "self-update feed: http for a local test, a bad hash dropped")
    t.check(SelfUpdate.parseFeed(Data(#"{"url":"https://x/F.ipa"}"#.utf8), feedURL: feed) == nil, "self-update feed: no version, no offer")
    t.check(SelfUpdate.parseFeed(Data("not json".utf8), feedURL: feed) == nil, "self-update feed: junk, no offer")
    let noted = SelfUpdate.parseFeed(Data(#"{"version":"1.3","url":"F.ipa","notes":"  Faster signing.  "}"#.utf8), feedURL: feed)
    t.check(noted?.notes == "Faster signing." && offer?.notes == nil, "self-update feed: notes trimmed, absent is nil")

    do {
    // The launch alert: newer, not skipped, at most once a day.
    let pNow = Date(timeIntervalSince1970: 2_000_000_000)
    let run = V(short: "1.2", build: "7")
    let newer = SelfUpdate.Offer(version: V(short: "1.3", build: "9"), location: .remote(feed), sizeBytes: nil, sha256: nil)
    t.check(SelfUpdate.shouldPrompt(newer, running: run, skipped: nil, snooze: nil, now: pNow), "self-update prompt: newer version asks")
    t.check(!SelfUpdate.shouldPrompt(newer, running: run, skipped: "1.3 (9)", snooze: nil, now: pNow), "self-update prompt: skipped version stays quiet")
    t.check(SelfUpdate.shouldPrompt(newer, running: run, skipped: "1.2 (8)", snooze: nil, now: pNow), "self-update prompt: a later version than the skipped one asks")
    // Later means nothing for a day. Update only hides that version. Once it's updated, both are over.
    let later = SelfUpdate.Snooze(at: pNow, running: run, only: nil)
    let nextBuild = SelfUpdate.Offer(version: V(short: "1.3", build: "10"), location: newer.location, sizeBytes: nil, sha256: nil)
    func asks(_ offer: SelfUpdate.Offer, _ snooze: SelfUpdate.Snooze, after: TimeInterval, running: V = run) -> Bool {
        SelfUpdate.shouldPrompt(offer, running: running, skipped: nil, snooze: snooze, now: pNow.addingTimeInterval(after))
    }
    t.check(!asks(newer, later, after: 3600) && !asks(nextBuild, later, after: 3600), "self-update prompt: Later quiets every version")
    t.check(asks(newer, later, after: 90_000), "self-update prompt: Later ends after a day")
    t.check(asks(nextBuild, later, after: 60, running: newer.version!), "self-update prompt: after an update the next build asks at once")
    t.check(asks(newer, later, after: -60), "self-update prompt: a clock set back doesn't stretch Later")
    let accepted = SelfUpdate.Snooze(at: pNow, running: run, only: newer.version)
    t.check(!asks(newer, accepted, after: 60), "self-update prompt: a cancelled update isn't offered again at once")
    t.check(asks(nextBuild, accepted, after: 60), "self-update prompt: a newer build than the cancelled one asks")
    t.check(asks(nextBuild, accepted, after: 60, running: newer.version!), "self-update prompt: ten updates a day are fine")
    var sameV = newer; sameV.version = run
    t.check(!SelfUpdate.shouldPrompt(sameV, running: run, skipped: nil, snooze: nil, now: pNow), "self-update prompt: same version never asks")
    var bare = newer; bare.version = nil
    t.check(!SelfUpdate.shouldPrompt(bare, running: run, skipped: nil, snooze: nil, now: pNow), "self-update prompt: a bare IPA link never asks")

    }

    let home = work.appendingPathComponent("e11/home").path
    try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
    t.check(SelfUpdate.source(fromArgument: "https://h.invalid/F.ipa", home: home) == .ipa(URL(string: "https://h.invalid/F.ipa")!), "self-update argument: https IPA")
    t.check(SelfUpdate.source(fromArgument: "http://192.168.1.5:8765/FastSign.ipa", home: home) == .ipa(URL(string: "http://192.168.1.5:8765/FastSign.ipa")!),
            "self-update argument: http on the LAN (DEBUG)")
    t.check(SelfUpdate.source(fromArgument: "https://h.invalid/latest.json", home: home) == .feed(URL(string: "https://h.invalid/latest.json")!), "self-update argument: a feed")
    let inside = URL(fileURLWithPath: home + "/Documents/FastSign.ipa").standardizedFileURL.resolvingSymlinksInPath()
    t.check(SelfUpdate.source(fromArgument: "file://" + home + "/Documents/FastSign.ipa", home: home) == .file(inside), "self-update argument: file URL in the container")
    t.check(SelfUpdate.source(fromArgument: "Documents/FastSign.ipa", home: home) == .file(inside), "self-update argument: path relative to the container")
    t.check(SelfUpdate.source(fromArgument: "/etc/passwd", home: home) == nil, "self-update argument: outside the container refused")
    t.check(SelfUpdate.source(fromArgument: "Documents/../../x.ipa", home: home) == nil, "self-update argument: .. out of the container refused")
    t.check(SelfUpdate.source(fromArgument: "  ", home: home) == nil && SelfUpdate.source(fromArgument: "https:///x", home: home) == nil,
            "self-update argument: empty or hostless refused")

    // MARK: Beta updates
    do {
        func offer(_ short: String, _ build: String, beta: Bool = false) -> SelfUpdate.Offer {
            SelfUpdate.Offer(version: V(short: short, build: build, beta: beta), location: .remote(URL(string: "https://x/F.ipa")!),
                             sizeBytes: nil, sha256: nil)
        }
        let stable = offer("1.1", "9"), beta = offer("1.1", "10", beta: true), next = offer("1.1.1", "12")
        let onStable = V(short: "1.1", build: "9"), onBeta = V(short: "1.1", build: "10", beta: true)
        func choose(_ s: SelfUpdate.Offer?, _ b: SelfUpdate.Offer?, _ wants: Bool, _ running: V) -> SelfUpdate.Choice? {
            SelfUpdate.choose(stable: s, beta: b, wantsBeta: wants, running: running)
        }
        t.check(choose(stable, beta, true, onStable) == .update(beta), "beta: on, the beta is offered over Stable")
        t.check(choose(stable, beta, false, onStable) == .upToDate(onStable), "beta: off, the beta is never offered")
        t.check(choose(next, beta, true, onBeta) == .update(next), "beta: a Stable that overtakes the beta reaches beta users")
        t.check(choose(stable, nil, true, onStable) == .upToDate(onStable), "beta: no beta feed leaves Stable working")
        t.check(choose(next, nil, true, onStable) == .update(next), "beta: no beta feed still offers a new Stable")
        t.check(choose(nil, beta, true, onStable) == .update(beta), "beta: the beta is offered when Stable can't be read")
        t.check(choose(nil, beta, false, onStable) == nil, "beta: off and no Stable feed, nothing to say")
        t.check(choose(stable, beta, true, onBeta) == .upToDate(onBeta), "beta: on the newest beta, up to date")
        t.check(choose(stable, beta, false, onBeta) == .returnToStable(stable), "beta: off while on a beta offers Return to Stable")
        t.check(choose(next, beta, false, onBeta) == .update(next), "beta: off, a newer Stable is an ordinary update")
        t.check(choose(stable, nil, false, V(short: "1.2", build: "20")) == .upToDate(onStable), "beta: a newer build that isn't a beta never goes back")
        t.check(!SelfUpdate.shouldPrompt(stable, running: onBeta, skipped: nil, snooze: nil, now: Date()), "beta: the launch alert never offers Stable backwards")

        // Refusals: only the exact Stable that was named.
        var info = fsInfo; info["CFBundleShortVersionString"] = "1.1"; info["CFBundleVersion"] = "9"
        var going = target; going.running = onBeta
        t.check(SelfUpdate.refusal(info: info, target: going) != nil, "return to Stable: refused unless asked for")
        going.returningTo = onStable
        t.check(SelfUpdate.refusal(info: info, target: going) == nil, "return to Stable: the named version goes ahead")
        info["CFBundleVersion"] = "8"
        t.check(SelfUpdate.refusal(info: info, target: going) != nil, "return to Stable: any other older version is refused")
        info["CFBundleVersion"] = "9"; info["FSReleaseChannel"] = "beta"
        t.check(SelfUpdate.refusal(info: info, target: going) != nil, "return to Stable: a beta isn't Stable")

        // Names, the stamp, the feed and older records.
        t.check(onBeta.description == "1.1 Beta (10)" && onBeta.title == "1.1 Beta (10)" && onStable.title == "1.1", "beta: named 1.1 Beta (10)")
        t.check(V(info: ["CFBundleShortVersionString": "1.1", "CFBundleVersion": "10", "FSReleaseChannel": "beta"]) == onBeta, "beta: read from the stamp")
        let feedJSON = Data(#"{"version":"1.1","build":"10","url":"beta/F.ipa","channel":"beta"}"#.utf8)
        let parsed = SelfUpdate.parseFeed(feedJSON, feedURL: URL(string: "https://fastsign.dev/ios/beta.json")!)
        t.check(parsed?.version == onBeta && parsed?.location == .remote(URL(string: "https://fastsign.dev/ios/beta/F.ipa")!), "beta: the feed says beta")
        t.check((try? JSONDecoder().decode(V.self, from: Data(#"{"short":"1.1","build":"9"}"#.utf8))) == onStable, "beta: a version saved by an older FastSign reads")
        let back = SelfUpdate.Pending(bundleID: running, from: onBeta, to: onStable, startedAt: Date())
        t.check(SelfUpdate.outcome(back, running: onStable, bundleID: running, now: Date()) == .returned(onStable), "return to Stable: the next launch says so")
        t.check(SelfUpdate.outcome(back, running: onBeta, bundleID: running, now: Date()) == .notApplied(onBeta), "return to Stable: iOS refusing it is reported")
    }
}
