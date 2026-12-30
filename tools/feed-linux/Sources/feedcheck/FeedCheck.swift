// How the feed's rows turn into builds and groups, and everything we do with them.

import Foundation

struct Fixture: Decodable {
    var hostedBase: String
    var pick: FeedRow
    var rows: [FeedRow]
}

@main
struct FeedCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("usage: feedcheck ROWS_JSON")
            exit(2)
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))

        var passed = 0, failed = 0
        func check(_ ok: Bool, _ what: @autoclosure () -> String) {
            if ok { passed += 1 } else { failed += 1; print("FAIL: \(what())") }
        }

        // From a row to a build: links, names, details, checks, groups.
        let (base, rows) = (fixture.hostedBase, fixture.rows)
        let builds = rows.compactMap { FeedParse.build(from: $0, hostedBase: base) }
        check(builds.count == rows.count, "every row maps")
        check(rows.compactMap { FeedParse.build(from: $0, hostedBase: nil) }.count == rows.filter { $0.ipa != nil }.count,
              "hosted rows need a base")
        let b1 = builds.first { $0.feedID == "000000000001" }!
        check(b1.downloadURL.absoluteString == base + "uploads/app1.ipa", "hosted URL \(b1.downloadURL)")
        check(b1.id == "000000000001", "build id is the feed id")
        check(b1.rawName == "Tweak 1" && b1.displayName == "App 1", "names")
        let b9 = builds.first { $0.feedID == "000000000009" }!
        check(b9.inspection?.encrypted == true && b9.inspection?.sizeBytes == 5009 && b9.inspection?.extensions == ["Widget"],
              "inspection from facts")
        for (arches, whole, want) in [([("armv7", true), ("arm64", nil)], true, false), ([("armv7", true), ("arm64", false)], true, false),
                                      ([("armv7", true), ("arm64", true)], true, true), ([("arm64", false), ("arm64e", true)], true, true),
                                      ([("armv7", true)], true, true), ([], true, true), ([], nil, nil)] as [([(String, Bool?)], Bool?, Bool?)] {
            var row = rows[0]
            row.encrypted = whole
            row.slices = arches.isEmpty ? nil : arches.map { .init(arch: $0.0, encrypted: $0.1) }
            check(row.runsEncrypted == want, "encrypted by slice \(arches): \(String(describing: row.runsEncrypted))")
        }
        check(builds.first { $0.feedID == "000000000006" }?.inspection?.injectedLibraries == ["Tweak.dylib"], "injected")
        check(builds.first { $0.feedID == "000000000002" }?.inspection == nil, "no inspection without facts")
        check(builds.first { $0.feedID == "00000000000c" }?.facts?.hasWatchApp == false, "inspected lists mean none")
        let pick = FeedParse.build(from: fixture.pick, hostedBase: base)!
        check(pick.displayName == "Pick One" && pick.pickNote != nil, "pick name")
        let groups = Grouping.groups([pick] + builds)
        check(groups["com.example.app1"]?.name == "Pick One", "pick names its group: \(groups["com.example.app1"]?.name ?? "-")")
        check(groups["com.example.app2"]?.name == "App 2", "feed names the group")
        check(NameCleaner.variant(b1, groupName: "App 1") == "Tweak 1", "variant is the tweak")

        // The name we show for a build, without the uploader's junk. nil if it's just the app. These are all real.
        let labels: [(String, String, String, String?)] = [
            ("YTKACE (1.2.2) - Bonus Tweaks (mrdrvt99) iOS 16+", "YouTube", "TubeVault", "YTKACE 1.2.2"),
            ("YouMod + Bonus Tweaks (2.1.0-BETA) - IPAVault - Patched", "YouTube", "TubeVault", "YouMod 2.1.0 beta"),
            ("YTPlus/YTLite Cracked (6.0.1 - iOS 15+ Support)", "YouTube", "TubeVault", "YTPlus/YTLite 6.0.1"),
            ("YouTube (YTKACE 1.2.0)", "YouTube", "ipavault", "YTKACE 1.2.0"),
            ("YouTube \u{2013} Original", "YouTube", "Google", nil),
            ("YTKACE for YouTube", "YouTube", "Google", "YTKACE"),
            ("Instagram (Sparkle 1.7.0 \u{00B7} no plugins)", "Instagram", "ipavault", "Sparkle 1.7.0"),
            ("Spotify (Retrine 1.0.1 b15)", "Spotify", "ipavault", "Retrine 1.0.1 b15"),
            ("Taurus (v0.60.5-BETA2) IPAVault - Not Patched", "Spotify", "TubeVault", "Taurus 0.60.5 beta 2"),
            ("EeveeSpotify-5.8.8-9.0.26", "Spotify", "x", "EeveeSpotify 5.8.8"),
            ("Twitter (NFB 7.4.1)", "X", "x", "NFB 7.4.1"),
            ("Game - Idle RPG", "Game", "x", nil),
            ("DontEatMyContent, MaxTubeSections", "YouTube", "x", nil),
            ("YouTube (DontEatMyContent, MaxTubeSections)", "YouTube", "x", nil),
            ("YouTube, lightly tweaked", "YouTube", "x", nil),
            ("YouTube (YTKACE, Beta)", "YouTube", "x", "YTKACE, Beta"),
            ("Nuvio Enhanced", "Nuvio Enhanced", "scholars lounge", nil),
        ]
        for (raw, group, source, want) in labels {
            let got = NameCleaner.label(rawName: raw, groupName: group, source: source)?.text
            check(got == want, "label \(raw) -> \(got ?? "nil"), want \(want ?? "nil")")
        }
        func lb(_ raw: String, _ version: String, _ date: String, icon: String? = nil) -> CatalogueBuild {
            CatalogueBuild(rawName: raw, bundleID: "com.google.ios.youtube", developer: "", version: version, date: date,
                           size: nil, minOS: nil, iconURL: icon.flatMap(URL.init(string:)),
                           downloadURL: URL(string: "https://x/\(raw.hashValue)\(version)")!, sourceName: "TubeVault",
                           sourceURL: nil, appURL: nil, pickNote: nil)
        }
        // Apple ID cuts: dropped beside their full build, kept when they're all a tweak or app has.
        let cuts = Grouping.groups([
            lb("Instagram (RyukGram 2.0.0)", "410.0", "2026-12-15"),
            lb("Instagram (RyukGram 2.0.0 \u{00B7} no plugins)", "410.0", "2026-12-15"),
            lb("Instagram (Taurus 0.61.0 \u{00B7} no plugins)", "409.0", "2026-12-14"),
            lb("Apollo Reborn (No Extensions)", "409.0", "2026-12-13"),
        ])["com.google.ios.youtube"]?.builds.map(\.rawName) ?? []
        check(cuts == ["Instagram (RyukGram 2.0.0)", "Instagram (Taurus 0.61.0 \u{00B7} no plugins)", "Apollo Reborn (No Extensions)"],
              "Apple ID cuts beside a full build go, lone ones stay: \(cuts)")
        check(Grouping.groups([lb("RyukGram (no plugins)", "1", "2026-12-01")])["com.google.ios.youtube"]?.builds.count == 1,
              "an app that only has a cut keeps it")
        let liveC = Grouping.groups([lb("LiveContainer", "3.0", "2026-12-01"), lb("LiveContainer+SideStore", "3.0", "2026-12-02")])
        check(liveC["com.google.ios.youtube"]?.builds.map(\.rawName) == ["LiveContainer"], "SideStore bundled copies go beside the plain app")
        let yt = AppGroup(id: "com.google.ios.youtube", name: "YouTube", builds: [
            lb("YTKACE (1.2.2) - Bonus Tweaks (IPAVault) iOS 16+", "21.33.6", "2026-12-15",
               icon: "https://static.vecteezy.com/yt.png"),
            lb("YTKACE (1.2.2) - Bonus Tweaks (mrdrvt99)", "21.50.4", "2026-12-14", icon: "https://files.example/icon/1.png"),
            lb("YouMod (2.0.0)", "21.33.6", "2026-12-13", icon: "https://static.vecteezy.com/yt.png"),
            lb("YouTube", "21.38.2", "2026-12-12", icon: "https://is1-ssl.mzstatic.com/yt.png"),
            lb("YouTube", "21.24.3", "2026-12-12"),
        ])
        let distinct = yt.distinctBuilds(excluding: nil)
        check(distinct.map { yt.variant(of: $0) ?? $0.version } == ["YTKACE 1.2.2", "YouMod 2.0.0", "21.38.2"],
              "distinct builds \(distinct.map { yt.variant(of: $0) ?? $0.version })")
        check(distinct.first?.version == "21.50.4", "newest app version wins a duplicate")
        check(yt.distinctBuilds(excluding: yt.builds[1]).count == 2, "current build's duplicates are left out")
        check(yt.iconURL?.host() == "is1-ssl.mzstatic.com", "Apple's artwork beats stock images: \(yt.iconURL?.absoluteString ?? "-")")

        // Trending had an old build. Everyone was downloading WQ Files 0.9.71, but the developer already had 0.9.72.
        // Search, the app page and Get should all give you 0.9.72, and never another tweak.
        let wqRepo = """
        {"name": "kolbicz", "apps": [{"name": "WQ Files", "bundleIdentifier": "cz.kolbi.wqfiles", "developerName": "kolbicz",
          "versions": [{"version": "0.9.72", "date": "2026-12-15", "downloadURL": "https://kolbi.cz/wq-0.9.72.ipa", "size": 4100000}]}]}
        """
        let wqSource = FeedParse.builds(from: try JSONDecoder().decode(AltSource.self, from: Data(wqRepo.utf8)),
                                        sourceURL: URL(string: "https://kolbi.cz/repo.json")!, fallbackSource: "kolbicz")
        func wqRow(_ id: String, _ version: String, _ date: String, tweak: String? = nil, downloads: Int? = nil) throws -> FeedRow {
            var row: [String: Any] = ["id": id, "displayName": "WQ Files", "bundleID": "cz.kolbi.wqfiles", "version": version,
                                      "date": date, "dev": "@ipavault", "ipa": "https://ipavault.example/\(id).ipa"]
            if let tweak { row["tweak"] = tweak }
            if let downloads { row["downloads"] = downloads }
            return try JSONDecoder().decode(FeedRow.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let trendRow = try wqRow("9fe4a7ea18ba", "0.9.71", "2026-12-14", downloads: 390)
        let wqFeed = try [trendRow, wqRow("9fe4a7ea1863", "0.9.63", "2026-12-13"),
                          wqRow("9fe4a7ea1899", "0.9.70", "2026-12-16", tweak: "WQ Files (Plus 2.0)")]   // a tweak, newer upload
            .compactMap { FeedParse.build(from: $0, hostedBase: nil) }
        let wqGroups = Grouping.groups(wqFeed + wqSource)
        let wq = wqGroups["cz.kolbi.wqfiles"]
        check(wq?.builds.count == 4, "WQ Files: one group across both sources (\(wq?.builds.count ?? 0))")
        let trended = FeedParse.build(from: trendRow, hostedBase: nil)!
        let resolved = Grouping.current(trended, in: wqGroups)
        check(resolved.version == "0.9.72" && resolved.sourceName == "kolbicz",
              "trending 0.9.71 resolves to the newest build: \(resolved.version) from \(resolved.sourceName)")
        check(wq?.newest.version == "0.9.72", "newest is by version, not upload date: \(wq?.newest.version ?? "-")")
        check(wq?.rowBuild.version == "0.9.72", "row Get offers the newest: \(wq?.rowBuild.version ?? "-")")
        let update = wq?.update(from: "0.9.63", variant: nil)
        check(update?.id == resolved.id, "Get and the update check agree: \(update?.version ?? "nil") vs \(resolved.version)")
        let tweakBuild = wqFeed.first { $0.feedID == "9fe4a7ea1899" }!
        check(wq?.freshest(like: tweakBuild).id == tweakBuild.id, "a tweak stays on its own line")
        check(wq?.update(from: "0.9.60", variant: wq?.variant(of: tweakBuild))?.id == tweakBuild.id, "tweak update stays on its line")
        check(wq?.update(from: "0.9.72", variant: nil) == nil, "no update when already newest")
        check(Grouping.current(resolved, in: wqGroups).id == resolved.id, "the newest resolves to itself")
        // Someone else uploads the same version again later. Keep the one that was asked for, it might be one of our
        // picks.
        let reup = wqSource[0]
        var later = reup; later.downloadURL = URL(string: "https://mirror.example/wq.ipa")!; later.date = "2026-12-17"; later.sourceName = "mirror"
        check(Grouping.current(reup, in: Grouping.groups(wqSource + [later])).id == reup.id, "a same-version re-upload doesn't replace it")

        // For tweaks the tweak's version counts, not the app's, and a release beats a beta. This really happened:
        // Taurus 0.60.6 got swapped for 0.60.5-BETA2, because that one had a newer Spotify.
        func spotRow(_ id: String, _ version: String, _ tweak: String, pick: String? = nil) throws -> FeedRow {
            var row: [String: Any] = ["id": id, "displayName": "Spotify", "bundleID": "com.spotify.client", "version": version,
                                      "date": "2026-12-09", "dev": "@ipavault", "ipa": "https://ipavault.example/\(id).ipa",
                                      "tweak": tweak]
            if let pick { row["pickNote"] = pick }
            return try JSONDecoder().decode(FeedRow.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let spotPick = FeedParse.build(from: try spotRow("5b0000000001", "9.1.90", "Taurus 0.60.6", pick: "Taurus 0.60.6 · repo"), hostedBase: nil)!
        let spotRows = try [spotRow("5b0000000002", "9.2.0", "Taurus (v0.60.5-BETA2)"),
                            spotRow("5b0000000003", "9.1.90", "Taurus (v0.61.0-BETA)"),
                            spotRow("5b0000000004", "9.1.90", "Taurus (v0.60.5)")]
            .compactMap { FeedParse.build(from: $0, hostedBase: nil) }
        let spot = Grouping.groups([spotPick] + spotRows)["com.spotify.client"]
        check(spot.map { g in Set(([spotPick] + spotRows).map { g.line(of: $0) }).count } == 1, "every Taurus build is on one line")
        check(spot?.freshest(like: spotPick).id == spotPick.id,
              "the Taurus 0.60.6 pick isn't swapped for an older or beta Taurus: got \(spot.map { $0.variant(of: $0.freshest(like: spotPick)) ?? "-" } ?? "-")")
        check(spot?.rowBuild.id == spotPick.id, "row Get keeps the pick")
        let newerTaurus = FeedParse.build(from: try spotRow("5b0000000005", "9.1.80", "Taurus (v0.60.7)"), hostedBase: nil)!
        check(Grouping.groups([spotPick, newerTaurus] + spotRows)["com.spotify.client"]?.freshest(like: spotPick).id == newerTaurus.id,
              "a newer Taurus release still replaces the pick, even on an older Spotify")
        let withNewer = Grouping.groups([spotPick, newerTaurus] + spotRows)["com.spotify.client"]
        check(withNewer?.update(from: "9.1.90", variant: "Taurus 0.60.6")?.id == newerTaurus.id,
              "update check: a newer Taurus is offered even though its Spotify is older")
        check(withNewer?.update(from: "9.1.80", variant: "Taurus 0.60.7") == nil, "update check: already on the newest Taurus")

        // Repos keep older builds for older iOS versions. Get takes the newest one your phone can run. If there isn't
        // one, just the newest.
        let osRepo = """
        {"name": "r", "apps": [
          {"name": "Tube", "bundleIdentifier": "x.tube", "versions": [{"version": "2.0", "date": "2026-12-10", "downloadURL": "https://r.example/t2.ipa", "minOSVersion": "17.0"}]},
          {"name": "Tube", "bundleIdentifier": "x.tube", "versions": [{"version": "1.5", "date": "2026-12-01", "downloadURL": "https://r.example/t15.ipa", "minOSVersion": "15.0"}]}]}
        """
        let osBuilds = FeedParse.builds(from: try JSONDecoder().decode(AltSource.self, from: Data(osRepo.utf8)),
                                        sourceURL: URL(string: "https://r.example/repo.json")!, fallbackSource: "r")
        let savedOS = AppGroup.deviceOS
        AppGroup.deviceOS = "16.4"
        let tubeOld = Grouping.groups(osBuilds)["x.tube"]
        check(tubeOld?.rowBuild.version == "1.5", "iOS 16 gets the build it can run: \(tubeOld?.rowBuild.version ?? "-")")
        check(tubeOld?.update(from: "1.0", variant: nil)?.version == "1.5", "iOS 16 update stays runnable")
        AppGroup.deviceOS = "26.2"
        let tubeNew = Grouping.groups(osBuilds)["x.tube"]
        check(tubeNew?.rowBuild.version == "2.0", "iOS 26 gets the newest: \(tubeNew?.rowBuild.version ?? "-")")
        AppGroup.deviceOS = "14.0"
        check(Grouping.groups(osBuilds)["x.tube"]?.rowBuild.version == "2.0", "nothing runs: the newest stands in")
        AppGroup.deviceOS = savedOS

        // Version order.
        let less: [(String, String)] = [("1.5.9", "1.5.14"), ("1.0", "1.0.1"), ("1.99.99", "2.0"), ("9", "10"),
                                         ("1.9", "1.20240101123456789012"), ("v2.0-beta1", "v2.0-beta2"), ("", "0.0.1"),
                                         ("1.1.0-beta.13", "1.1.0"), ("1.1.0-beta.9", "1.1.0-beta.13"), ("1.0.9", "1.1.0-beta.1"),
                                         ("1.1.0-beta.13", "1.1.1-beta.1"), ("1.0.5 Beta 8", "1.0.5"), ("2.1.0-BETA", "2.1"),
                                         ("1.0-alpha.9", "1.0-beta.1"), ("1.0-beta.2", "1.0rc1"), ("1.0-rc.1", "1.0"),
                                         ("2.7.0-nightly.20261220.1041", "2.7.0"), ("1.0.0", "1.0.0-b24")]
        for (a, b) in less {
            check(VersionOrder.compare(a, b) == -1 && VersionOrder.compare(b, a) == 1, "\(a) < \(b)")
        }
        for (a, b) in [("1.0", "1.0.0"), ("v2.01", "2.1"), ("20.49.3", "20.49.03")] {
            check(VersionOrder.compare(a, b) == 0, "\(a) == \(b)")
        }
        let nuvio = ["1.1.0", "1.1.0-beta.13", "1.1.0-beta.12"].map { version in
            CatalogueBuild(rawName: "Nuvio", bundleID: "x.nuvio", developer: "", version: version, date: "2026-12-29", size: nil, minOS: nil,
                           iconURL: nil, downloadURL: URL(string: "https://r.example/\(version).ipa")!, sourceName: "r", sourceURL: nil,
                           appURL: nil, pickNote: nil, feedID: nil, displayName: nil, facts: nil)
        }
        let stable = Grouping.groups(nuvio)["x.nuvio"]
        check(stable?.newest.version == "1.1.0", "the finished version leads: \(stable?.newest.version ?? "-")")
        check(stable?.update(from: "1.1.0", variant: nil) == nil, "and a beta of it is no update")
        check(stable?.update(from: "1.1.0-beta.13", variant: nil)?.version == "1.1.0", "but it is one for the beta")
        check(VersionOrder.compare(version: "1.0", build: "10", date: "", version: "1.0", build: "9", date: "") == 1, "build tiebreak")
        check(VersionOrder.compare(version: "1.0", build: nil, date: "2026-12-14", version: "1.0", build: "9", date: "2026-12-13") == 1,
              "date tiebreak")
        check(VersionOrder.compare(version: "1.1", build: "1", date: "2020-01-01", version: "1.0", build: "99", date: "2026-01-01") == 1,
              "version first")

        // Search: one row for each app. Accents and capitals don't matter, and it finds names, developers, tweaks,
        // bundle IDs and typos.
        func sb(_ raw: String, _ bundle: String, dev: String = "", version: String = "1.0", tweaks: [String]? = nil) -> CatalogueBuild {
            var b = CatalogueBuild(rawName: raw, bundleID: bundle, developer: dev, version: version, date: "2026-12-10",
                                   size: nil, minOS: nil, iconURL: nil,
                                   downloadURL: URL(string: "https://x/\(bundle)/\(raw.utf8.count)/\(version)/\(raw.hashValue)")!,
                                   sourceName: NameCleaner.sourceLabel(dev), sourceURL: nil, appURL: nil, pickNote: nil)
            if let tweaks { b.facts = BuildFacts(tweaks: tweaks) }
            return b
        }
        let catalogue: [CatalogueBuild] = [
            sb("YouTube", "com.google.ios.youtube", dev: "@ipavault", version: "21.38.2"),
            sb("YouTube (Taurus 2.1)", "com.google.ios.youtube", dev: "@ipavault", version: "21.30.1"),
            sb("YouTube (Taurus 2.0)", "com.google.ios.youtube", dev: "Mango", version: "21.20.1"),
            sb("YouTube - Chroma", "com.google.ios.youtube", dev: "@ipavault", version: "21.10.1"),
            sb("YouMod (2.0.0)", "com.google.ios.youmod.lite", dev: "Mango", version: "2.0.0"),
            sb("Spotify", "com.spotify.client", dev: "@ipavault", version: "9.1.6", tweaks: ["EeveeSpotify"]),
            sb("Pokémon GO", "com.nianticlabs.pokemongo", dev: "Niantic", version: "0.330.0"),
            sb("WQ Files", "cz.kolbi.wqfiles", dev: "kolbicz", version: "0.9.72"),
            sb("Infuse 8", "com.firecore.infuse", dev: "@ipavault", version: "8.1"),
            sb("Spark Mail", "com.readdle.smartemail", dev: "Readdle", version: "3.20"),
        ]
        let searchGroups = Grouping.groups(catalogue)
        let searchIndex = SearchIndex.build(searchGroups)
        func top(_ q: String) -> SearchHit? { searchIndex.search(q, limit: 20).first }
        func ids(_ q: String) -> [String] { searchIndex.search(q, limit: 20).map { $0.group.id } }
        check(ids("youtube") == ["com.google.ios.youtube"], "one row per app across lines and sources: \(ids("youtube"))")
        check(top("you")?.group.id == "com.google.ios.youtube", "name prefix, more builds first: \(ids("you"))")
        check(top("POKEMON")?.group.id == "com.nianticlabs.pokemongo", "accent and case folded: \(ids("POKEMON"))")
        check(top("pokémon go")?.group.id == "com.nianticlabs.pokemongo", "accented query, two words")
        let taurus = top("taurus")
        check(taurus?.group.id == "com.google.ios.youtube" && taurus?.line == "taurus",
              "tweak name finds the app on that line: \(taurus?.group.id ?? "-") line \(taurus?.line ?? "nil")")
        check(top("youtube taurus")?.line == "taurus", "app and tweak words together: line \(top("youtube taurus")?.line ?? "nil")")
        check(top("eevee")?.group.id == "com.spotify.client", "feed tweak list matches: \(ids("eevee"))")
        check(top("kolbicz")?.group.id == "cz.kolbi.wqfiles", "developer matches: \(ids("kolbicz"))")
        check(top("readdle")?.group.id == "com.readdle.smartemail", "developer word matches: \(ids("readdle"))")
        check(top("cz.kolbi")?.group.id == "cz.kolbi.wqfiles", "bundle ID matches: \(ids("cz.kolbi"))")
        check(top("smartemail")?.group.id == "com.readdle.smartemail", "bundle ID without dots: \(ids("smartemail"))")
        check(top("spotfy")?.group.id == "com.spotify.client", "one typo: \(ids("spotfy"))")
        check(top("yuotube")?.group.id == "com.google.ios.youtube", "swapped letters: \(ids("yuotube"))")
        check(top("wq fils")?.group.id == "cz.kolbi.wqfiles", "typo in a second word: \(ids("wq fils"))")
        check(top("infsue")?.group.id == "com.firecore.infuse", "swap inside a short name: \(ids("infsue"))")
        check(ids("zzqxv").isEmpty, "nonsense finds nothing: \(ids("zzqxv"))")
        check(ids("spx").isEmpty, "three letters get no typo allowance: \(ids("spx"))")
        check(top("spo")?.group.id == "com.spotify.client", "three-letter prefix still works")
        check(searchIndex.search("you", limit: 1).count == 1, "limit respected")
        check(top("spotify")!.score > top("spotfy")!.score, "exact ranks above a typo")
        let ytGroup = searchGroups["com.google.ios.youtube"]!
        check(ytGroup.lineNames.map(\.name) == ["", "Taurus", "Chroma"], "lines plain first, then by builds: \(ytGroup.lineNames.map(\.name))")
        check(ytGroup.newest(onLine: "taurus")?.version == "21.30.1", "newest on the Taurus line")
        check(ytGroup.line(ofVariant: "Taurus 2.1") == "taurus", "recorded variant maps back to its line")
        check(Fuzzy.prefixDistance(Array("spotfy".utf8), Array("spotify".utf8), limit: 1) == 1, "distance spotfy/spotify")
        check(Fuzzy.prefixDistance(Array("yuotube".utf8), Array("youtube".utf8), limit: 1) == 1, "distance with a swap")
        check(Fuzzy.prefixDistance(Array("tele".utf8), Array("telegram".utf8), limit: 1) == 0, "a prefix is distance 0")
        check(Fuzzy.prefixDistance(Array("abcd".utf8), Array("wxyz".utf8), limit: 1) == 2, "far words stop at limit + 1")

        // Canonical app identity (FeedRow.app -> CatalogueBuild.groupKey).
        let foldedRow = FeedRow(id: "sp2", displayName: "Spotify", tweak: "EeveeSpotify", bundleID: "app.pegasus6716.nectarine107",
                                app: "com.spotify.client", version: "9.1.8", date: "2026-12-16", ts: 2, dev: "@ipavault",
                                hosted: "tg-ipa/s.ipa", ipa: nil)
        let foldedBuild = FeedParse.build(from: foldedRow, hostedBase: "https://fastsign.dev/")!
        check(foldedBuild.groupKey == "com.spotify.client", "FeedRow.app groups under canonical app ID")
        let canonicalGroups = Grouping.groups([catalogue[5], foldedBuild])
        check(canonicalGroups.count == 1 && canonicalGroups["com.spotify.client"]?.builds.count == 2,
              "folded Spotify build joins com.spotify.client")

        appsChecks(check)
        forkChecks(check)

        print("feedcheck: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
