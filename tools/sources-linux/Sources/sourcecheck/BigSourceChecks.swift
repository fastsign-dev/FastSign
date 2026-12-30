// Huge sources: reading them bit by bit, showing them, and only grouping again what changed.

import Foundation

/// Every app of a source in one go, for `run real`.
struct EveryApp: Decodable { var apps: [LossyApp] }

func bigSourceChecks() {
    scanChecks()
    wordChecks()
    pageChecks()
    passChecks()
    let once = SourceRules.freshFor
    check(RefreshRules.age(download: nil, conditional: false) == once && RefreshRules.age(download: 2_000_000, conditional: false) == once,
          "refresh: an ordinary source every 15 minutes")
    check(RefreshRules.age(download: 60_000_000, conditional: true) == 3600 && RefreshRules.age(download: 60_000_000, conditional: false) == 6 * 3600,
          "refresh: a big download much less often")
}

private func app(_ name: String, _ id: String = "a.b", more: String = "") -> String {
    #"{"name":"\#(name)","bundleIdentifier":"\#(id)","version":"1.0","downloadURL":"https://x.example/\#(name.hashValue).ipa"\#(more)}"#
}

private func scanChecks() {
    func names(_ text: String) -> [String]? {
        guard case .success(let source) = parse(Data(text.utf8)) else { return nil }
        return source.builds.map(\.rawName)
    }
    let two = "[" + app("One") + "," + app("Two") + "]"
    check(names(#"{"apps":\#(two)}"#) == ["One", "Two"], "scan: the least a source can say")
    check(names("\u{FEFF} \n{ \"apps\" : \(two) , \"name\" : \"N\" } \n") == ["One", "Two"], "scan: a byte order mark, spaces, and the name last")
    check(names(#"{"news":[{"apps":[1,{"apps":[]}],"title":"\"}]\\"}],"apps":\#(two),"x":null}"#) == ["One", "Two"], "scan: brackets in text and another apps list")
    check(names(##"{"apps":\##(two)}"##) == ["One", "Two"], "scan: a key written in codes")
    check(names(#"{"apps":[\#(app("One")),{"name":oops},\#(app("Two"))]}"#) == ["One", "Two"], "scan: an app that isn't JSON is the only one lost")
    check(names(#"{"apps":[\#(app("One")),null,7,"x",[],\#(app("Two")),]}"#) == ["One", "Two"], "scan: things that aren't apps, and a comma too many")
    if case .success(let source) = parse(Data(#"{"name":"A \"B\" é","iconURL":"https://x.example/i.png","identifier":5,"apps":[null,\#(app("One"))]}"#.utf8)) {
        check(source.name == "A \"B\" é" && source.identifier == "5" && source.iconURL?.lastPathComponent == "i.png", "scan: the source's own fields")
        check(source.skipped == [SkippedApp(name: "App 1", reason: .unreadable)], "scan: skipped apps keep their number")
    } else { check(false, "scan: fields") }
    for (bad, why) in [(#"{"apps":\#(two)"#, "cut short"), (#"{"apps":[\#(app("One"))"#, "cut short in the list"), (#"{"apps":\#(two)} x"#, "something after it"),
                       (#"{"apps":{}}"#, "apps that isn't a list"), ("[]", "a list"), ("", "nothing"), ("{", "a brace"), ("<html>{}</html>", "a web page"),
                       (#"{"apps" \#(two)}"#, "no colon"), (#"{"name":"x}"#, "a string that never ends"), (#"{"name":"x\"}"#, "an escaped quote at the end")] {
        check(names(bad) == nil && problem(parse(Data(bad.utf8))) == .notASource, "scan: refused, \(why)")
    }
    check(names(#"{"apps":[]}"#) == [], "scan: an empty list")
    for encoding in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian] {
        let wide = #"{"apps":\#(two)}"#.data(using: encoding)!
        if case .success(let source) = parse(wide) { check(source.builds.count == 2, "scan: UTF-16") } else { check(false, "scan: UTF-16 (\(encoding))") }
    }
    // More than one batch, in order.
    let many = (0..<1000).map { app("App \($0)", "a.b\($0)") }
    check(names("{\"apps\":[" + many.joined(separator: ",\n ") + "]}") == (0..<1000).map { "App \($0)" }, "scan: a thousand apps, in order")
}

private func wordChecks() {
    let text = #"{"apps":[\#(app("Plain")),\#(app("Chat", "a.chat", more: #","subtitle":"Talk to \"friends\"","localizedDescription":"Long.""#))]}"#
    let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! Data(text.utf8).write(to: place)
    guard let file = SourceFile(at: place, temporary: true), let source = try? SourceParse.parse(file, sourceURL: srcURL, sourceID: "s") else {
        return check(false, "words: file")
    }
    // The file is replaced and deleted while the builds are still around.
    try! Data("{}".utf8).write(to: place, options: .atomic)
    try! FileManager.default.removeItem(at: place)
    check(source.builds[0].about == nil && source.builds[0].note == nil, "words: none")
    check(source.builds[1].about == "Talk to \"friends\"", "words: read when asked: \(source.builds[1].about ?? "nil")")
    var changed = source.builds[1]
    changed.version = "2"
    check(changed != source.builds[1] && source.builds[1].version == "1.0" && changed.about == source.builds[1].about, "words: a changed copy keeps them")
    let saved = try! JSONDecoder().decode(CatalogueBuild.self, from: JSONEncoder().encode(changed))
    check(saved.about == "Talk to \"friends\"" && saved.version == "2" && saved.id == changed.id, "words: saved with the build")
    check(file.isSame(as: SourceFile(Data(text.utf8))) && !file.isSame(as: SourceFile(Data((text + " ").utf8))), "file: the same bytes")
}

private func made(_ name: String, _ id: String, date: String = "2026-12-01", version: String = "1.0", link: String? = nil) -> CatalogueBuild {
    CatalogueBuild(rawName: name, bundleID: id, developer: "", version: version, date: date,
                   downloadURL: URL(string: "https://x.example/" + (link ?? id + name.filter(\.isLetter)) + version)!, sourceName: "S", sourceID: "s")
}

private func pageChecks() {
    let builds = [made("Zebra", "z"), made("Apple 10", "a10", date: "2026-12-03"), made("Apple 9", "a9", date: "2026-12-02")]
        + (0..<20).map { made("Many \($0)", "m\($0)", date: "2026-11-\(10 + $0)") }
    let parsed = ParsedSource(name: "S", identifier: nil, iconURL: nil, builds: builds, skipped: [])
    let page = parsed.page
    check(page.apps.count == 23 && page.apps.first?.rawName == "Apple 9" && page.apps[1].rawName == "Apple 10" && page.apps.last?.rawName == "Zebra", "page: by name")
    check(page.newest.count == 23 && page.newest.prefix(4).map(\.rawName) == ["Apple 10", "Apple 9", "Zebra", "Many 19"], "page: newest \(page.newest.map(\.rawName))")
    check(page.apps(in: .newest) == page.newest && page.apps(in: .name) == page.apps, "page: both orders")
    let mixed = [made("Undated", "u", date: ""), made("Tool 10", "t10"), made("Old", "o", date: "2024-01-01"), made("Tool 9", "t9")]
    let mixedPage = ParsedSource(name: "S", identifier: nil, iconURL: nil, builds: mixed, skipped: []).page
    check(mixedPage.newest.map(\.rawName) == ["Tool 9", "Tool 10", "Old", "Undated"], "page: same day by name, no date last")
    check(page.newestDay == "2026-12-03", "page: newest day")
    let groups = Grouping.groups(builds)
    check(SourcePage.make(rows: parsed.rows, groups: groups, last: page) === page, "page: kept when nothing changed")
    // Another source has a newer build of one of them: the same row, standing for that build.
    let newer = Grouping.groups(builds + [made("Zebra", "z", version: "2.0")])
    check(SourcePage.make(rows: parsed.rows, groups: newer, last: page) !== page, "page: made again when a row stands for another build")
    check(SourcePage.empty.apps.isEmpty && SourcePage.empty.newest.isEmpty && SourcePage.empty.newestDay.isEmpty, "page: empty")
    let rows = page.searchRows(groups)
    check(SourceSearch.find("many 1", in: [.init(name: "my source", rows: rows)]).count == 11, "page: search")
    check(SourceSearch.find("source zebra", in: [.init(name: "my source", rows: rows)]).map(\.build.rawName) == ["Zebra"], "page: search by the source's name too")

    var seed: UInt64 = 7
    let numbers = (0..<20_000).map { i -> (Int, Int) in
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (Int(seed >> 33) % 500, i)
    }
    let sorted = numbers.parallelSorted { $0.0 < $1.0 }
    check(sorted.count == 20_000 && zip(sorted, sorted.dropFirst()).allSatisfy { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }, "sorting on all cores keeps ties in order")
}

private func passChecks() {
    let one = [made("Spotify", "s", version: "9.2"), made("Spotify (Taurus 1.0)", "s", version: "9.1"), made("Spotify (Taurus 1.1)", "s", version: "9.0"), made("Notes", "n")]
    let first = Grouping.pass(one)
    let same = Grouping.pass(one.map { made($0.rawName, $0.bundleID, version: $0.version) }, after: first)
    check(same.groups == first.groups, "pass: the same builds")
    let next = one + [made("Spotify (Taurus 1.2)", "s", version: "8.0"), made("New", "x")]
    let grown = Grouping.pass(next, after: first), fresh = Grouping.groups(next)
    check(grown.groups == fresh && grown.groups["s"]?.newest(onLine: "taurus")?.version == "8.0", "pass: a changed app is worked out again")
    let less = Grouping.pass([one[3]], after: grown)
    check(less.groups.keys.sorted() == ["n"], "pass: an app that's gone goes")
    let index = SearchIndex.build(grown.groups, after: SearchIndex.build(first.groups))
    check(index.entries.count == 3 && index.search("taurus", limit: 9).first?.group.builds.count == 4, "pass: the index follows")
}
