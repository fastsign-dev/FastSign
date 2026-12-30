import Foundation

// enginecheck tests WORKDIR
//
// Everything that works without a certificate.

final class TestRun {
    var failures = 0
    var count = 0
    func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail())") }
    }
}

func writePlist(_ obj: [String: Any], _ url: URL, _ format: PropertyListSerialization.PropertyListFormat) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: obj, format: format, options: 0).write(to: url)
}

func readPlist(_ url: URL) throws -> (dict: [String: Any], binary: Bool) {
    let data = try Data(contentsOf: url)
    let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    return (obj, data.starts(with: Array("bplist00".utf8)))
}

func eq(_ a: Any?, _ b: Any?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b])
}

/// One stored file each, with something in the list of files that isn't true.
func runBrokenZipTests(_ t: TestRun, work: URL) throws {
    func le(_ v: UInt64, _ width: Int) -> [UInt8] { (0..<width).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * $0)) } }
    func zip(_ name: String, size: UInt64 = 4, offset: UInt64 = 0, claims: UInt64? = nil, times: Int = 1) throws -> URL {
        let file = Array("a.bin".utf8), body: [UInt8] = [1, 2, 3, 4]
        let local = le(0x0403_4B50, 4) + le(20, 2) + le(0, 20) + le(5, 2) + le(0, 2) + file + body
        let big = size >= 0xFFFF_FFFF || offset >= 0xFFFF_FFFF || claims != nil
        let values = claims != nil ? [] : le(size, 8) + le(4, 8) + le(offset, 8)
        let extra = big ? le(1, 2) + le(claims ?? 24, 2) + values : []
        let mark: UInt64 = 0xFFFF_FFFF
        var entry = le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 12)
        entry += le(big ? mark : 4, 4) + le(big ? mark : size, 4) + le(5, 2) + le(UInt64(extra.count), 2) + le(0, 10)
        entry += le(big ? mark : offset, 4) + file + extra
        let list = [[UInt8]](repeating: entry, count: times).flatMap { $0 }
        let end = le(0x0605_4B50, 4) + le(0, 4) + le(UInt64(times), 2) + le(UInt64(times), 2) + le(UInt64(list.count), 4)
            + le(UInt64(local.count), 4) + le(0, 2)
        let url = work.appendingPathComponent(name + ".zip")
        try Data(local + list + end).write(to: url)
        return url
    }
    let good = try ZipReader(url: zip("good", times: 2))
    t.check(good.entry("a.bin").flatMap { try? good.read($0) } == Data([1, 2, 3, 4]), "zip: a file by its name")
    t.check(good.entry("b.bin") == nil, "zip: a name that isn't there")
    let copy = work.appendingPathComponent("copy.bin")
    try good.extract(good.entries[0], to: copy)
    t.check(try Data(contentsOf: copy) == Data([1, 2, 3, 4]), "zip: a file straight to disk")
    t.check(((try? ZipReader(url: zip("extra", claims: 24))) != nil), "zip: zip64 sizes that would be past the end are ignored")
    t.check((try? ZipReader(url: zip("huge", size: .max))) == nil, "zip: a size no app has")
    t.check((try? ZipReader(url: zip("sum", size: 1 << 49, times: 3))) == nil, "zip: sizes that add up to too much")
    let far = try ZipReader(url: zip("far", offset: .max))
    t.check((try? far.read(far.entries[0])) == nil, "zip: a file that starts past the end")
    let long = try ZipReader(url: zip("long", size: 1 << 40))
    t.check((try? long.read(long.entries[0])) == nil, "zip: a file longer than the zip")
}

func runTests(work: URL) throws -> Int32 {
    let t = TestRun()
    let fm = FileManager.default
    try? fm.removeItem(at: work)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)

    // 22 bytes that say "look in front of me" when there's nothing in front.
    let stub = work.appendingPathComponent("stub.ipa")
    try Data([0x50, 0x4B, 5, 6] + [UInt8](repeating: 0xFF, count: 18)).write(to: stub)
    t.check((try? ZipReader(url: stub)) == nil, "zip: only an end record, asking for zip64")
    try runBrokenZipTests(t, work: work)

    // MARK: InfoPlistEditor fidelity: the synthetic plist_fidelity data, binary and XML.
    let date = Date(timeIntervalSince1970: 1_577_934_245) // 2020-01-02 03:04:05 UTC
    func fidelityInfo(_ id: String) -> [String: Any] {
        ["CFBundleIdentifier": id, "CFBundleExecutable": "Syn", "CFBundleName": "Syn", "Date": date,
         "Data": Data([0, 1, 0xff]), "Real": 1.5, "RealWhole": 2.0, "Big": 1 << 40, "Neg": -7,
         "Uni": "café \u{1F600}", "Esc": "a & b < c > d \" '", "Empty": [String: Any](), "EmptyArr": [Any](),
         "Bool": false, "Nested": ["a": [1, ["b": "c"]]], "CFBundleURLTypes": [["CFBundleURLSchemes": ["syn"]]]]
    }
    for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
        let tag = format == .binary ? "binary" : "xml"
        let app = work.appendingPathComponent("fid-\(tag)/Syn.app")
        let info = fidelityInfo("com.fastsign.syn")
        try writePlist(info, app.appendingPathComponent("Info.plist"), format)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.share", "CFBundleExecutable": "Share",
                        "Ref": "com.fastsign.syn.share and com.fastsign.synthetic",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]],
                       app.appendingPathComponent("PlugIns/Share.appex/Info.plist"), format)
        let before = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let shareBefore = try Data(contentsOf: app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))

        // No change asked: both files stay byte for byte.
        var same = SigningPlan(finalBundleID: "com.fastsign.syn")
        same.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.syn", entitlements: [:]),
                        .init(relativePath: "PlugIns/Share.appex", originalID: "com.fastsign.syn.share", finalID: "com.fastsign.syn.share", entitlements: [:])]
        let noLog = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: same, checkScheme: nil)
        let after = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let shareAfter = try Data(contentsOf: app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))
        t.check(noLog.isEmpty && after == before && shareAfter == shareBefore,
                "\(tag): nothing asked, nothing written (byte-identical)", "\(noLog)")

        // New ID and display name.
        var plan = SigningPlan(finalBundleID: "com.fastsign.renamed")
        plan.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.renamed", entitlements: [:]),
                        .init(relativePath: "PlugIns/Share.appex", originalID: "com.fastsign.syn.share", finalID: "com.fastsign.renamed.share", entitlements: [:])]
        var opts = SignOptions()
        opts.bundleID = "com.fastsign.renamed"
        opts.displayName = "  Renamed \u{1F680}  "
        let log = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: "fsck07")
        let (got, binary) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(binary == (format == .binary), "\(tag): format kept")
        t.check(got["CFBundleIdentifier"] as? String == "com.fastsign.renamed", "\(tag): CFBundleIdentifier set")
        t.check(got["CFBundleDisplayName"] as? String == "Renamed \u{1F680}", "\(tag): display name set and trimmed, emoji intact",
                "\(got["CFBundleDisplayName"] ?? "nil")")
        t.check(got["CFBundleName"] as? String == "Syn", "\(tag): CFBundleName untouched")
        let schemes = (got["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        t.check(schemes == ["syn", "fsck07"], "\(tag): check scheme appended, app's own kept", "\(schemes)")
        var changedKeys: [String] = []
        for (k, v) in info where !["CFBundleIdentifier", "CFBundleURLTypes"].contains(k) && !eq(v, got[k]) { changedKeys.append(k) }
        t.check(changedKeys.isEmpty, "\(tag): every other value identical (dates, data, reals, big ints, unicode)", "\(changedKeys)")
        t.check((got["Date"] as? Date) == date, "\(tag): date not shifted", "\(got["Date"] ?? "nil")")
        let (share, _) = try readPlist(app.appendingPathComponent("PlugIns/Share.appex/Info.plist"))
        t.check(share["CFBundleIdentifier"] as? String == "com.fastsign.renamed.share", "\(tag): nested CFBundleIdentifier")
        t.check(share["Ref"] as? String == "com.fastsign.syn.share and com.fastsign.synthetic", "\(tag): free text not rewritten")
        t.check(log.count >= 3, "\(tag): changes logged", "\(log)")
    }

    // MARK: References, App Groups, .appexpt, prefix rule.
    do {
        let app = work.appendingPathComponent("b15/App.app")
        try writePlist(["CFBundleIdentifier": "com.orig", "CFBundleExecutable": "App",
                        "BGTaskSchedulerPermittedIdentifiers": ["com.orig.refresh", "com.other.task"],
                        "AppGroup": "group.com.orig"], app.appendingPathComponent("Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.orig.watchext", "CFBundleExecutable": "W",
                        "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "com.orig.watchkitapp"],
                                        "NSExtensionFileProviderDocumentGroup": "group.com.orig"]],
                       app.appendingPathComponent("PlugIns/W.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.original.other", "CFBundleExecutable": "O",
                        "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": "com.orig.point"],
                        "WKCompanionAppBundleIdentifier": "com.origx"],
                       app.appendingPathComponent("Extensions/O.appex/Info.plist"), .xml)
        try writePlist(["EXExtensionPointIdentifier": "com.orig.point", "EXExtensionPointSDK": [String: Any]()],
                       app.appendingPathComponent("Extensions/P.appexpt/Info.plist"), .xml)
        var plan = SigningPlan(finalBundleID: "com.new")
        plan.bundles = [.init(relativePath: "/", originalID: "com.orig", finalID: "com.new", entitlements: [:]),
                        .init(relativePath: "PlugIns/W.appex", originalID: "com.orig.watchext", finalID: "com.new.watchext", entitlements: [:]),
                        .init(relativePath: "Extensions/O.appex", originalID: "com.original.other", finalID: "com.original.other", entitlements: [:])]
        plan.groupMap = ["group.com.orig": "group.com.new"]
        var opts = SignOptions()
        opts.bundleID = "com.new"
        _ = try InfoPlistEditor.apply(app: app, options: opts, plan: plan, checkScheme: nil)
        let main = try readPlist(app.appendingPathComponent("Info.plist")).dict
        t.check(main["BGTaskSchedulerPermittedIdentifiers"] as? [String] == ["com.new.refresh", "com.other.task"],
                "references: BGTaskSchedulerPermittedIdentifiers re-prefixed, others kept", "\(main["BGTaskSchedulerPermittedIdentifiers"] ?? "nil")")
        t.check(main["AppGroup"] as? String == "group.com.new", "references: App Group string mapped")
        let w = try readPlist(app.appendingPathComponent("PlugIns/W.appex/Info.plist"))
        let ext = w.dict["NSExtension"] as? [String: Any]
        t.check((ext?["NSExtensionAttributes"] as? [String: Any])?["WKAppBundleIdentifier"] as? String == "com.new.watchkitapp",
                "references: WKAppBundleIdentifier (nested deep) re-prefixed")
        t.check(ext?["NSExtensionFileProviderDocumentGroup"] as? String == "group.com.new", "references: FileProvider document group mapped")
        t.check(w.dict["CFBundleIdentifier"] as? String == "com.new.watchext" && !w.binary, "references: nested ID set, XML kept")
        let o = try readPlist(app.appendingPathComponent("Extensions/O.appex/Info.plist")).dict
        t.check((o["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String == "com.new.point",
                "references: EXExtensionPointIdentifier re-prefixed")
        t.check(o["WKCompanionAppBundleIdentifier"] as? String == "com.origx", "references: com.origx is not under com.orig (prefix + dot)")
        t.check(o["CFBundleIdentifier"] as? String == "com.original.other", "unprefixed nested ID kept")
        let pt = try readPlist(app.appendingPathComponent("Extensions/P.appexpt/Info.plist")).dict
        t.check(pt["EXExtensionPointIdentifier"] as? String == "com.new.point", "references: .appexpt point re-prefixed")
    }

    // MARK: Failures name the file.
    do {
        let app = work.appendingPathComponent("bad/App.app")
        try fm.createDirectory(at: app.appendingPathComponent("PlugIns/X.appex"), withIntermediateDirectories: true)
        try writePlist(["CFBundleIdentifier": "com.a", "CFBundleExecutable": "A"], app.appendingPathComponent("Info.plist"), .xml)
        try Data("not a plist".utf8).write(to: app.appendingPathComponent("PlugIns/X.appex/Info.plist"))
        var plan = SigningPlan(finalBundleID: "com.b")
        plan.bundles = [.init(relativePath: "/", originalID: "com.a", finalID: "com.b", entitlements: [:]),
                        .init(relativePath: "PlugIns/X.appex", originalID: "com.a.x", finalID: "com.b.x", entitlements: [:])]
        do {
            _ = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: plan, checkScheme: nil)
            t.check(false, "broken nested Info.plist refused")
        } catch let f as InfoPlistEditor.Failure {
            t.check(f.file == "PlugIns/X.appex/Info.plist", "broken nested Info.plist refused, file named", f.description)
        }
    }

    // MARK: EncryptedCode: extensions go, the app's own code is signed with a warning, plain names.
    do {
        typealias P = EncryptedCode
        t.check(P.removal(encryptedParts: []) == nil, "encrypted: nothing encrypted is fine")
        t.check(P.removal(encryptedParts: ["App", "Frameworks/F.framework/F", "libtweak.dylib"]) == nil, "encrypted: the app's own code is signed")
        t.check(P.removal(encryptedParts: ["App", "PlugIns/S.appex/S"])?.bundles == ["PlugIns/S.appex"],
                "encrypted: the app's own code stays when an extension goes")
        let whole = "This IPA is still encrypted from the App Store, so it probably won't open. A decrypted IPA will."
        let part = "Part of this app is still encrypted from the App Store, so it may not open."
        for (parts, want) in [([], nil), (["PlugIns/S.appex/S", "Watch/W.app/W"], nil), (["App", "Frameworks/F.framework/F"], whole),
                              (["Frameworks/F.framework/F"], part), (["libtweak.dylib", "PlugIns/S.appex/S"], part)] as [([String], String?)] {
            t.check(P.warning(encryptedParts: parts) == want, "encrypted: warning for \(parts)", P.warning(encryptedParts: parts) ?? "nil")
        }
        let mixed = P.removal(encryptedParts: ["PlugIns/B.appex/B", "PlugIns/A.appex/Frameworks/X.framework/X", "Watch/W.app/W"])
        t.check(mixed?.bundles == ["PlugIns/A.appex", "PlugIns/B.appex", "Watch"], "encrypted: bundles to drop", "\(String(describing: mixed))")
        t.check(mixed?.names == ["the A extension", "the B extension", "the Apple Watch app"], "encrypted: names", "\(String(describing: mixed))")
        let note = P.removalNote(bundles: mixed?.bundles ?? [])
        t.check(note == "Removed the A and B extensions and the Apple Watch app: they're still encrypted from the App Store. The app works without them.",
                "encrypted: user note", note)
        // The same apps twice, once by looking at their extensions and once by the folder names only.
        let corpus: [(String, [String: String], String)] = [
            ("discord", ["PlugIns/BroadcastUpload.appex": "com.apple.broadcast-services-upload",
                         "PlugIns/NotificationService.appex": "com.apple.usernotifications.service",
                         "PlugIns/Share.appex": "com.apple.share-services"],
             "Removed the screen sharing, notification and share extensions: they're still encrypted from the App Store. The app works without them."),
            ("instagram", ["PlugIns/InstagramNotificationExtension.appex": "com.apple.usernotifications.service",
                           "PlugIns/InstagramShareExtension.appex": "com.apple.share-services"],
             "Removed the notification and share extensions: they're still encrypted from the App Store. The app works without them."),
            ("spotify", ["PlugIns/IntentsExtension.appex": "com.apple.intents-service",
                         "PlugIns/MessagesExtension.appex": "com.apple.message-payload-provider",
                         "PlugIns/NotificationContentExtension.appex": "com.apple.usernotifications.content-extension",
                         "PlugIns/NotificationServiceExtension.appex": "com.apple.usernotifications.service"],
             "Removed the Siri and notification extensions and the iMessage app: they're still encrypted from the App Store. The app works without them."),
            ("widget", ["PlugIns/DiscordWidget.appex": "com.apple.widgetkit-extension"],
             "Removed the widget: it's still encrypted from the App Store. The app works without it."),
        ]
        for (name, points, want) in corpus {
            for (how, pts) in [("points", points), ("folder names", [:])] {
                let note = P.removalNote(bundles: points.keys.sorted(), points: pts)
                t.check(note == want, "encrypted: note \(name) from \(how)", note)
            }
        }
        let preflight = P.removal(encryptedParts: ["PlugIns/Share.appex/Share", "PlugIns/W.appex/W"],
                                  points: ["PlugIns/W.appex": "com.apple.widgetkit-extension"])?.preflight
        t.check(preflight == "Its share extension and its widget are still encrypted from the App Store, so FastSign removes them. The app works without them.",
                "encrypted: preflight copy", preflight ?? "nil")
        t.check(P.label(of: "AppClips/C.app") == .init(what: nil, noun: "App Clip"), "encrypted: App Clip label")
        t.check(P.label(of: "PlugIns/FooBarExtension.appex") == .init(what: "FooBar", noun: "extension"), "encrypted: unknown extension keeps its name")
        t.check(P.phrase([.init(what: nil, noun: "widget"), .init(what: nil, noun: "widget")], article: "the") == "the widgets", "encrypted: two widgets")
        var insp = AppInspection(name: "a", bundleID: "b", version: "", build: "", minimumOS: "", sizeBytes: 0, encrypted: true,
                                 injectedLibraries: [], extensions: [], iconPNG: nil)
        t.check(insp.encryptionWarning == whole, "encrypted: feed data (main binary encrypted, no part detail) warns")
        insp.encryptedParts = ["PlugIns/S.appex/S"]
        t.check(insp.encryptionWarning == nil, "encrypted: extension-only doesn't warn")
        insp.encryptedParts = ["App", "PlugIns/S.appex/S"]
        t.check(insp.encryptionWarning == whole, "encrypted: main executable plus extension warns")
    }

    // MARK: AppInspector: which slice's encryption counts, and whose minimum iOS.
    do {
        func le(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { d, v in withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } } }
        func be(_ values: [UInt32]) -> Data { le(values.map(\.byteSwapped)) }
        func slice(_ cpu: UInt32, crypt: UInt32, minOS: UInt32) -> Data {
            let wide = cpu == 0x0100_000c
            let commands = le(wide ? [0x2c, 24, 0x1000, 0x1000, crypt, 0] : [0x21, 20, 0x1000, 0x1000, crypt]) + le([0x32, 24, 2, minOS << 16, 0, 0])
            let head = le([wide ? 0xfeed_facf : 0xfeed_face, cpu, 0, 2, 2, UInt32(commands.count), 0] + (wide ? [0] : [])) + commands
            return head + Data(count: 256 - head.count)
        }
        func fat(_ slices: [Data]) -> Data {
            var head = be([0xcafe_babe, UInt32(slices.count)]), body = Data()
            for s in slices {
                head += be([s[4..<8].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }, 0, UInt32(4096 + body.count), UInt32(s.count), 2])
                body += s
            }
            return head + Data(count: 4096 - head.count) + body
        }
        func inspect(_ name: String, _ code: Data, plistOS: String?) throws -> AppInspection {
            let app = work.appendingPathComponent("slices/\(name)/Old.app")
            var info: [String: Any] = ["CFBundleIdentifier": "com.fastsign.old", "CFBundleExecutable": "Old"]
            info["MinimumOSVersion"] = plistOS
            try writePlist(info, app.appendingPathComponent("Info.plist"), .xml)
            try code.write(to: app.appendingPathComponent("Old"))
            t.check(try AppInspector.signingFacts(app: app).encryptedParts == AppInspector.inspect(app: app).encryptedParts ?? [], "slices: \(name): the page and the signer agree")
            return try AppInspector.inspect(app: app)
        }
        let (arm, arm64): (UInt32, UInt32) = (12, 0x0100_000c)
        let half = try inspect("half", fat([slice(arm, crypt: 1, minOS: 9), slice(arm64, crypt: 0, minOS: 9)]), plistOS: "9.3")
        t.check(!half.encrypted && half.arm64 == true, "slices: an encrypted 32-bit slice beside a clear 64-bit one isn't encrypted")
        t.check(half.minimumOS == "9.3" && half.builtForOS == nil, "slices: an older binary says nothing about iOS", half.builtForOS ?? "")
        t.check(try inspect("both", fat([slice(arm, crypt: 1, minOS: 9), slice(arm64, crypt: 1, minOS: 9)]), plistOS: "9.3").encryptedParts == ["Old"], "slices: both encrypted is encrypted")
        t.check(try inspect("wide", fat([slice(arm, crypt: 0, minOS: 9), slice(arm64, crypt: 1, minOS: 9)]), plistOS: "9.3").encrypted, "slices: an encrypted 64-bit slice is encrypted")
        t.check(try inspect("narrow", slice(arm, crypt: 1, minOS: 9), plistOS: "9.3").encrypted, "slices: a 32-bit app that is encrypted says so")
        let lowered = try inspect("lowered", slice(arm64, crypt: 0, minOS: 18), plistOS: "15.0")
        t.check(lowered.minimumOS == "15.0" && lowered.builtForOS == "18.0", "minimum iOS: the Info.plist's, with the binary's beside it", "\(lowered.minimumOS) \(lowered.builtForOS ?? "nil")")
        let unsaid = try inspect("unsaid", slice(arm64, crypt: 0, minOS: 18), plistOS: nil)
        t.check(unsaid.minimumOS == "18.0" && unsaid.builtForOS == nil, "minimum iOS: the binary's when the Info.plist has none", unsaid.minimumOS)
    }

    // MARK: EncryptedCode with the planner: which encrypted extensions are worth a note.
    do {
        let app = work.appendingPathComponent("b26/Syn.app")
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn"], app.appendingPathComponent("Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.share", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]],
                       app.appendingPathComponent("PlugIns/Share.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.widget", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
                       app.appendingPathComponent("PlugIns/Widget.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.watchkitapp"], app.appendingPathComponent("Watch/W.app/Info.plist"), .xml)
        func profile(_ appID: String) throws -> ProvisioningProfile {
            let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"],
                                        "Entitlements": ["application-identifier": "TEAM123456." + appID]]
            return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        }
        let parts = ["PlugIns/Share.appex/Share", "Watch/W.app/W"]
        let points = EncryptedCode.extensionPoints(app: app, encryptedParts: parts)
        t.check(points == ["PlugIns/Share.appex": "com.apple.share-services"], "encrypted: extension points read from Info.plist", "\(points)")
        let bundles = EncryptedCode.removal(encryptedParts: parts, points: points)?.bundles ?? []
        t.check(bundles == ["PlugIns/Share.appex", "Watch"], "encrypted planner: removes the share extension and Watch", "\(bundles)")
        let wild = try profile("*")
        var options = SignOptions()
        let first = EntitlementPlanner.plan(app: app, profile: wild, options: options)
        let extra = EncryptedCode.keptBy(planRemoving: first.remove, bundles)
        t.check(extra == ["PlugIns/Share.appex"], "encrypted wildcard: only the share extension needs removing (Watch goes anyway)", "\(extra)")
        options.removeExtensions += extra
        let second = EntitlementPlanner.plan(app: app, profile: wild, options: options)
        t.check(EncryptedCode.keptBy(planRemoving: second.remove, bundles).isEmpty, "encrypted wildcard: replan removes every encrypted bundle", "\(second.remove)")
        t.check(second.remove.contains("PlugIns/Share.appex") && !second.remove.contains("PlugIns/Widget.appex"),
                "encrypted wildcard: the decrypted widget stays", "\(second.remove)")
        t.check(EncryptedCode.removalNote(bundles: extra, points: points)
                == "Removed the share extension: it's still encrypted from the App Store. The app works without it.", "encrypted wildcard: note")
        let explicit = try profile("com.fastsign.syn")
        let ex = EntitlementPlanner.plan(app: app, profile: explicit, options: SignOptions())
        t.check(EncryptedCode.keptBy(planRemoving: ex.remove, bundles) == ["PlugIns/Share.appex"],
                "encrypted explicit: extensions stay, so only the encrypted share extension needs removing", "\(ex.remove)")
        t.check(!ex.remove.contains("PlugIns/Widget.appex"), "explicit: the widget stays", "\(ex.remove)")
        let widget = ex.bundles.first { $0.relativePath == "PlugIns/Widget.appex" }
        t.check(widget?.entitlements["application-identifier"] as? String == explicit.applicationIdentifier,
                "explicit: the widget is signed with the profile's application-identifier, like the app")
        for (pattern, covers) in [("com.*", true), ("app.*", false), ("*", true)] {
            let some = try profile(pattern)
            // Other signers use the profile's as it is, and iOS only installs over a copy with exactly the same one.
            let same = EntitlementPlanner.plan(app: app, profile: some, options: SignOptions(), whole: ["com.other"])
            t.check(same.bundles.count == 3 && same.bundles.allSatisfy { $0.entitlements["application-identifier"] as? String == some.applicationIdentifier },
                    "wildcard \(pattern): signed with the profile's App ID, extensions too", "\(same.bundles.map(\.entitlements))")
            let plan = EntitlementPlanner.plan(app: app, profile: some, options: SignOptions(), whole: ["com.fastsign.syn"])
            t.check(plan.bundles.map { $0.entitlements["keychain-access-groups"] as? [String] } == same.bundles.map { $0.entitlements["keychain-access-groups"] as? [String] },
                    "wildcard \(pattern): the keychain groups don't depend on it")
            let ids = plan.bundles.compactMap { $0.entitlements["application-identifier"] as? String }
            t.check(ids.count == plan.bundles.count && ids.allSatisfy { Entitlements.matches(pattern: some.applicationIdentifier, value: $0) },
                    "wildcard \(pattern): an app that keeps its whole App ID gets one the profile covers, extensions too", "\(ids)")
            t.check((ids.first == "TEAM123456.com.fastsign.syn") == covers && plan.finalBundleID == "com.fastsign.syn",
                    "wildcard \(pattern): the app's own ID when it's covered, and always its own bundle ID", "\(ids)")
        }
    }

    // MARK: SpacePlan: stage arithmetic.
    do {
        let mb: Int64 = 1 << 20
        var p = SpacePlan(ipa: 1000 * mb, unpacked: 2500 * mb, zipped: 2501 * mb, largestMachO: 100 * mb, keepsIPA: false, virtualZip: false)
        // Downloading: unzip 3500, sign 2500, package 5001, install 5001, and 100+25+50 to be safe.
        t.check(p.peak == (5001 + 175) * mb, "space: download peak = U+Z + L + 1% + 50 MB", "\(p.peak / mb) MB")
        t.check(p.needFree(onDisk: p.ipa) == (4001 + 175) * mb, "space: the downloaded IPA already on disk counts", "\(p.needFree(onDisk: p.ipa) / mb)")
        t.check(p.peak > 2 * p.ipa, "space: 1 GB IPA, 2.5 GB unpacked, beats a plain 2x check")
        p.keepsIPA = true
        t.check(p.peak == (6001 + 175) * mb, "space: local import keeps the IPA through packaging", "\(p.peak / mb)")
        p.virtualZip = true
        t.check(p.peak == (6000 + 175) * mb, "space: virtual zip: I + U + installd", "\(p.peak / mb)")
        p.keepsIPA = false
        t.check(p.peak == (5000 + 175) * mb && p.needBeforePackaging == (2500 + 175) * mb, "space: virtual zip download", "\(p.peak / mb)")
        let e = SpacePlan.estimate(ipaBytes: 100 * mb, unpackedBytes: nil, keepsIPA: false)
        t.check(e?.unpacked == 320 * mb, "space: estimate from the IPA size assumes 3.2x unpacked")
        let s = SpacePlan.estimate(ipaBytes: 100 * mb, unpackedBytes: nil, keepsIPA: false, streamed: true)
        t.check(s?.peak == (100 + 320 + 50) * mb + 320 * mb / 100, "space: faster signing needs the IPA and iOS's copy, nothing unpacked", "\((s?.peak ?? 0) / mb)")
        t.check(s?.needFree(onDisk: 100 * mb) == (320 + 50) * mb + 320 * mb / 100, "space: faster signing, IPA already there")
        t.check(SpacePlan.roundUp(0) == 0 && SpacePlan.roundUp(1) == 4096 && SpacePlan.roundUp(4097) == 8192,
                "space: unpacked files count whole 4 KB blocks")
        t.check(VirtualZip.enabled == false, "virtual zip: virtual zip is off by default")
        var c = ByteCoverage()
        c.add(900, 1000)               // a suffix range first
        t.check(!c.covers(1000), "ranges: a suffix range alone isn't the whole file")
        c.add(0, 400); c.add(600, 900)
        t.check(!c.covers(1000) && c.ranges.count == 2, "ranges: a gap keeps it unfinished", "\(c.ranges)")
        t.check(c.total == 800, "ranges: only what went out counts", "\(c.total)")
        c.add(350, 650)
        t.check(c.total == 1000, "ranges: sent twice counts once", "\(c.total)")
        t.check(c.covers(1000) && c.ranges == [0...999], "ranges: covered once every byte went out", "\(c.ranges)")
        t.check(VirtualZipBody.crc32(Data("123456789".utf8)) == 0xCBF4_3926, "virtual zip: CRC-32 check value")
    }

    try customiseTests(t, work: work)
    try runInstallTests(t, work: work)
    try runAttemptTests(t, work: work)  // AttemptTests.swift
    try runHardenTests(t, work: work)   // HardenTests.swift
    try runTweakTests(t, work: work)    // TweakTests.swift
    try runStorageTests(t, work: work)  // StorageTests.swift
    runDownloadCheckTests(t)            // StorageTests.swift
    try runDeviceFitTests(t, work: work) // DeviceFitTests.swift
    try runSelfUpdateTests(t, work: work)
    runFasterSigningTests(t)
    try runPreloadTests(t, work: work)  // PreloadTests.swift
    runNexRevokeDNSTests(t)  // NexRevokeDNSTests.swift

    print("\(t.count - t.failures)/\(t.count) passed")
    return t.failures == 0 ? 0 : 1
}
