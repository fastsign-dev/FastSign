import Foundation

// Every option in Customise, and Install a Copy, on made-up apps with both kinds of plist.

func customiseTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default
    let date = Date(timeIntervalSince1970: 1_577_934_245)

    func profile(_ appID: String, groups: [String] = [], push: Bool = false) throws -> ProvisioningProfile {
        var ents: [String: Any] = ["application-identifier": "TEAM123456." + appID,
                                   "keychain-access-groups": ["TEAM123456.*"]]
        if !groups.isEmpty { ents["com.apple.security.application-groups"] = groups }
        if push { ents["aps-environment"] = "production" }
        let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements": ents]
        return try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
    }

    // MARK: Rules and naming
    t.check(CustomiseRules.isValidBundleID("com.google.ios.youtube.2"), "rules: numbered copy ID is valid")
    t.check(!CustomiseRules.isValidBundleID("com.google ios"), "rules: space refused")
    t.check(!CustomiseRules.isValidBundleID("com..x") && !CustomiseRules.isValidBundleID(".com.x") && !CustomiseRules.isValidBundleID("com.x."),
            "rules: empty parts refused")
    t.check(!CustomiseRules.isValidBundleID("youtube"), "rules: one part refused")
    t.check(!CustomiseRules.isValidBundleID("com.caf\u{E9}.x"), "rules: non-ASCII refused")
    t.check(CustomiseRules.isValidBundleID("com.a-b.C9"), "rules: hyphens and capitals fine")
    t.check(CustomiseRules.isValidVersion("21.50.4") && CustomiseRules.isValidVersion("3"), "rules: versions")
    t.check(!CustomiseRules.isValidVersion("1.2a") && !CustomiseRules.isValidVersion("1..2") && !CustomiseRules.isValidVersion(""),
            "rules: bad versions refused")
    let first = CopyNaming.next(bundleID: "com.google.ios.youtube", name: "YouTube", taken: ["com.google.ios.youtube"])
    t.check(first.bundleID == "com.google.ios.youtube.2" && first.name == "YouTube 2", "copy: first copy is .2, YouTube 2", "\(first)")
    let third = CopyNaming.next(bundleID: "com.google.ios.youtube", name: "YouTube",
                                taken: ["com.google.ios.youtube", "COM.google.ios.youtube.2"])
    t.check(third.bundleID == "com.google.ios.youtube.3" && third.name == "YouTube 3", "copy: a taken .2 (any case) moves to .3", "\(third)")
    t.check(CopyNaming.reinstall(remembered: "YouTube 2", installed: "YouTube 2", original: "YouTube") == "YouTube 2",
            "reinstall: a remembered name is signed again")
    t.check(CopyNaming.reinstall(remembered: nil, installed: "YouTube 2", original: "YouTube") == "YouTube 2",
            "reinstall: a name only the Library record has is signed again")
    t.check(CopyNaming.reinstall(remembered: "New", installed: "Old", original: "YouTube") == "New",
            "reinstall: a name changed since the install wins")
    t.check(CopyNaming.reinstall(remembered: nil, installed: "YouTube", original: "YouTube") == nil,
            "reinstall: an app under its own name is left alone")

    // MARK: SignOptions: old JSON decodes, defaults change nothing
    let old = try JSONDecoder().decode(SignOptions.self, from: Data(#"{"bundleID":"a.b","secondCopy":true,"removeExtensions":[]}"#.utf8))
    t.check(old.bundleID == "a.b" && old.secondCopy && old.notifications && old.keepURLSchemes && !old.fileSharing,
            "options: remembered JSON from an older build decodes with defaults")
    var hashed = SignOptions(); hashed.expectedSHA256 = "ab"
    t.check(!hashed.isCustomised && !SignOptions().isCustomised, "options: a feed hash isn't a customisation")
    var named = SignOptions(); named.proMotion = true
    t.check(named.isCustomised, "options: a switch is a customisation")
    let round = try JSONDecoder().decode(SignOptions.self, from: JSONEncoder().encode(named))
    t.check(round == named, "options: round trip")

    // MARK: The editor's draft, between an app and its duplicate
    var saved = SignOptions()
    saved.displayName = "Tube"; saved.iconID = "own"; saved.proMotion = true; saved.removeExtensions = ["Widget"]
    func draft(_ remembered: SignOptions) -> CustomiseDraft {
        CustomiseDraft(originalID: "com.a.app", originalName: "App", originalVersion: "1.0", remembered: remembered)
    }
    // Made a copy, then turned Duplicate off again. From then on it's saved as the original.
    var plainCopy = draft(SignOptions())
    plainCopy.bundleID = "com.a.app.2"; plainCopy.suggestName("App 2")
    t.check(plainCopy.isCopy && plainCopy.signOptions().displayName == "App 2", "draft: a duplicate has its own name")
    var back = plainCopy
    back.bundleID = "com.a.app"; back.adopt(saved, name: "Tube")
    t.check(back.signOptions() == saved, "draft: ending a duplicate keeps what the original was saved with", "\(back.signOptions())")
    var edited = plainCopy
    edited.options.gameMode = true; edited.iconID = "picked"; edited.name = "Mine"; edited.version = "2.0"
    edited.bundleID = "com.a.app"; edited.adopt(saved, name: "Tube")
    t.check(edited.iconID == "picked" && edited.name == "Mine" && edited.version == "2.0" && edited.options.gameMode
                && edited.options.proMotion && edited.options.removeExtensions == ["Widget"],
            "draft: edits made as a duplicate stay, the rest is the original's", "\(edited)")
    var removed = draft(saved)
    removed.iconID = nil; removed.options.proMotion = false; removed.adopt(saved, name: "Tube"); removed.adopt(saved, name: "Tube")
    t.check(removed.iconID == nil && !removed.options.proMotion && removed.name == "Tube",
            "draft: settling twice never undoes an edit")
    // A copy you've set up but never installed. It keeps its own settings, and they go when it does.
    var pending = SignOptions()
    pending.bundleID = "com.a.app.2"; pending.secondCopy = true; pending.displayName = "Second"; pending.iconID = "two"
    pending.notifications = false; pending.keepURLSchemes = false
    var there = draft(saved)
    there.bundleID = "com.a.app.2"; there.adopt(pending, name: "Second")
    t.check(there.signOptions() == pending, "draft: a saved duplicate comes back whole", "\(there.signOptions())")
    there.bundleID = "com.a.app"; there.adopt(saved, name: "Tube")
    t.check(there.signOptions() == saved, "draft: and doesn't leak into the original", "\(there.signOptions())")

    // MARK: Every option on a synthetic app, binary and XML
    for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
        let tag = format == .binary ? "binary" : "xml"
        let app = work.appendingPathComponent("cust-\(tag)/Syn.app")
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.fastsign.syn", "CFBundleExecutable": "Syn", "CFBundleName": "Syn",
            "CFBundleDisplayName": "Syn", "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45", "Date": date,
            "Uni": "caf\u{E9} \u{1F600}", "UISupportedDevices": ["iPhone13,2"], "AppIdentifierPrefix": "ABCDE12345.",
            "UIFileSharingEnabled": false,
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["syn"]]],
            "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconName": "AppIcon", "CFBundleIconFiles": ["AppIcon60x60"],
                                                     "UIPrerenderedIcon": false],
                              "CFBundleAlternateIcons": ["Dark": ["CFBundleIconName": "Dark"]]],
            "CFBundleIcons~ipad": ["CFBundlePrimaryIcon": ["CFBundleIconName": "AppIcon"]],
            "CFBundleIconName": "AppIcon",
        ]
        try writePlist(info, app.appendingPathComponent("Info.plist"), format)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.widget", "CFBundleExecutable": "W",
                        "CFBundleShortVersionString": "1.2.3", "UISupportedDevices": ["iPhone13,2"],
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
                       app.appendingPathComponent("PlugIns/W.appex/Info.plist"), format)
        try writePlist(["CFBundleIdentifier": "com.fastsign.syn.other", "CFBundleExecutable": "O",
                        "CFBundleShortVersionString": "9.9"],
                       app.appendingPathComponent("PlugIns/O.appex/Info.plist"), format)
        // Names in other languages: UTF-16 (Xcode used to write those), UTF-8, binary, a file without a name, and a
        // loctable.
        var de = Data([0xFF, 0xFE])
        for u in "/* Name */\n\"CFBundleDisplayName\" = \"Syn DE\";\n\"NSCameraUsageDescription\" = \"Kamera \\\"x\\\"\";\n".utf16 {
            de.append(UInt8(u & 0xFF)); de.append(UInt8(u >> 8))
        }
        try fm.createDirectory(at: app.appendingPathComponent("de.lproj"), withIntermediateDirectories: true)
        try de.write(to: app.appendingPathComponent("de.lproj/InfoPlist.strings"))
        try fm.createDirectory(at: app.appendingPathComponent("fr.lproj"), withIntermediateDirectories: true)
        try Data("\"CFBundleName\" = \"Syn FR\";\n".utf8).write(to: app.appendingPathComponent("fr.lproj/InfoPlist.strings"))
        try writePlist(["CFBundleDisplayName": "Syn JA", "Other": "x"], app.appendingPathComponent("ja.lproj/InfoPlist.strings"), .binary)
        try writePlist(["NSCameraUsageDescription": "Camera"], app.appendingPathComponent("en.lproj/InfoPlist.strings"), .binary)
        try writePlist(["es": ["CFBundleDisplayName": "Syn ES"], "it": ["NSCameraUsageDescription": "x"]],
                       app.appendingPathComponent("InfoPlist.loctable"), .binary)
        let enBefore = try Data(contentsOf: app.appendingPathComponent("en.lproj/InfoPlist.strings"))

        // The icon folder Customise writes (fake PNG bytes: the engine copies, it never decodes).
        let icon = work.appendingPathComponent("cust-\(tag)/icon")
        try fm.createDirectory(at: icon, withIntermediateDirectories: true)
        for f in CustomIcon.files { try Data("png \(f.pixels)".utf8).write(to: icon.appendingPathComponent(f.name)) }

        var plan = SigningPlan(finalBundleID: "com.fastsign.syn")
        plan.teamID = "TEAM123456"
        plan.bundles = [.init(relativePath: "/", originalID: "com.fastsign.syn", finalID: "com.fastsign.syn", entitlements: [:]),
                        .init(relativePath: "PlugIns/W.appex", originalID: "com.fastsign.syn.widget", finalID: "com.fastsign.syn.widget", entitlements: [:]),
                        .init(relativePath: "PlugIns/O.appex", originalID: "com.fastsign.syn.other", finalID: "com.fastsign.syn.other", entitlements: [:])]
        var o = SignOptions()
        o.displayName = "Syn \u{1F680}"
        o.version = "2.0"
        o.fileSharing = true; o.proMotion = true; o.gameMode = true; o.liquidGlassOff = true
        o.keepURLSchemes = false
        let log = try InfoPlistEditor.apply(app: app, options: o, plan: plan, checkScheme: "fsck03", icon: icon)
        let (got, binary) = try readPlist(app.appendingPathComponent("Info.plist"))
        t.check(binary == (format == .binary), "\(tag) customise: format kept")
        t.check(got["CFBundleDisplayName"] as? String == "Syn \u{1F680}" && got["CFBundleName"] as? String == "Syn",
                "\(tag) customise: name set, CFBundleName untouched")
        t.check(got["CFBundleShortVersionString"] as? String == "2.0" && got["CFBundleVersion"] as? String == "45",
                "\(tag) customise: version set, build untouched")
        t.check(got["UIFileSharingEnabled"] as? Bool == true && got["UISupportsDocumentBrowser"] as? Bool == true,
                "\(tag) file sharing sets both keys")
        t.check(got["CADisableMinimumFrameDurationOnPhone"] as? Bool == true, "\(tag) ProMotion")
        t.check(got["GCSupportsGameMode"] as? Bool == true, "\(tag) Game Mode")
        t.check(got["UIDesignRequiresCompatibility"] as? Bool == true, "\(tag) Liquid Glass off")
        t.check(got["UISupportedDevices"] == nil, "\(tag) UISupportedDevices removed")
        t.check(got["AppIdentifierPrefix"] as? String == "TEAM123456.", "\(tag) AppIdentifierPrefix is the signing team")
        let schemes = (got["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        t.check(schemes == ["fsck03"], "\(tag) copy: app's schemes removed, FastSign's check scheme re-added", "\(schemes)")
        let icons = got["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        t.check(primary?["CFBundleIconFiles"] as? [String] == ["FSIcon60x60"] && primary?["CFBundleIconName"] == nil,
                "\(tag) icon: CFBundleIcons names the loose PNGs, asset name gone", "\(primary ?? [:])")
        t.check(primary?["UIPrerenderedIcon"] as? Bool == false && icons?["CFBundleAlternateIcons"] != nil,
                "\(tag) icon: other icon keys kept")
        let pad = (got["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        t.check(pad?["CFBundleIconFiles"] as? [String] == ["FSIcon60x60", "FSIcon76x76", "FSIcon83.5x83.5"] && pad?["CFBundleIconName"] == nil,
                "\(tag) icon: iPad keys too")
        t.check(got["CFBundleIconFiles"] as? [String] == ["FSIcon60x60"] && got["CFBundleIconName"] == nil, "\(tag) icon: top-level keys")
        let written = CustomIcon.files.allSatisfy { f in
            (try? Data(contentsOf: app.appendingPathComponent(f.name))) == Data("png \(f.pixels)".utf8)
        }
        t.check(written, "\(tag) icon: every size copied to the app's root")
        t.check((got["Date"] as? Date) == date && got["Uni"] as? String == "caf\u{E9} \u{1F600}", "\(tag) customise: dates and unicode intact")
        let w = try readPlist(app.appendingPathComponent("PlugIns/W.appex/Info.plist")).dict
        t.check(w["CFBundleShortVersionString"] as? String == "2.0" && w["UISupportedDevices"] == nil,
                "\(tag) customise: extension follows the version, loses UISupportedDevices")
        let other = try readPlist(app.appendingPathComponent("PlugIns/O.appex/Info.plist")).dict
        t.check(other["CFBundleShortVersionString"] as? String == "9.9", "\(tag) customise: an extension on its own version keeps it")

        // Localised names.
        let deAfter = try Data(contentsOf: app.appendingPathComponent("de.lproj/InfoPlist.strings"))
        let deDict = try PropertyListSerialization.propertyList(from: deAfter, format: nil) as? [String: String]
        t.check(deAfter.starts(with: [0xFF, 0xFE]) && deDict?["CFBundleDisplayName"] == "Syn \u{1F680}"
                && deDict?["NSCameraUsageDescription"] == "Kamera \"x\"",
                "\(tag) localised names: UTF-16 strings renamed, stays UTF-16, other strings intact", "\(deDict ?? [:])")
        let frDict = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("fr.lproj/InfoPlist.strings")), format: nil) as? [String: String]
        t.check(frDict?["CFBundleDisplayName"] == "Syn \u{1F680}" && frDict?["CFBundleName"] == "Syn FR",
                "\(tag) localised names: a strings file with only CFBundleName gains the display name", "\(frDict ?? [:])")
        let ja = try readPlist(app.appendingPathComponent("ja.lproj/InfoPlist.strings"))
        t.check(ja.binary && ja.dict["CFBundleDisplayName"] as? String == "Syn \u{1F680}" && ja.dict["Other"] as? String == "x",
                "\(tag) localised names: binary strings renamed, stays binary")
        t.check(try Data(contentsOf: app.appendingPathComponent("en.lproj/InfoPlist.strings")) == enBefore,
                "\(tag) localised names: a strings file that doesn't name the app is untouched")
        let table = try readPlist(app.appendingPathComponent("InfoPlist.loctable")).dict
        t.check((table["es"] as? [String: Any])?["CFBundleDisplayName"] as? String == "Syn \u{1F680}"
                && (table["it"] as? [String: Any])?["CFBundleDisplayName"] == nil,
                "\(tag) localised names: loctable renamed where it names the app")
        t.check(!log.joined().contains("\u{2014}"), "\(tag) customise: log has no em dash")
    }

    // MARK: UISupportedDevices removal is unconditional
    do {
        let app = work.appendingPathComponent("i5/A.app")
        try writePlist(["CFBundleIdentifier": "com.a", "UISupportedDevices": ["iPhone10,1"]], app.appendingPathComponent("Info.plist"), .binary)
        var plan = SigningPlan(finalBundleID: "com.a")
        plan.bundles = [.init(relativePath: "/", originalID: "com.a", finalID: "com.a", entitlements: [:])]
        _ = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: plan, checkScheme: nil)
        t.check(try readPlist(app.appendingPathComponent("Info.plist")).dict["UISupportedDevices"] == nil,
                "UISupportedDevices removed with no options at all")
    }

    // MARK: A missing icon size fails with the file named
    do {
        let app = work.appendingPathComponent("icon-bad/A.app")
        try writePlist(["CFBundleIdentifier": "com.a"], app.appendingPathComponent("Info.plist"), .xml)
        let icon = work.appendingPathComponent("icon-bad/icon")
        try fm.createDirectory(at: icon, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: icon.appendingPathComponent(CustomIcon.files[0].name))
        t.check(!CustomIcon.isComplete(icon), "icon: an incomplete folder is noticed")
        var plan = SigningPlan(finalBundleID: "com.a")
        plan.bundles = [.init(relativePath: "/", originalID: "com.a", finalID: "com.a", entitlements: [:])]
        do {
            _ = try InfoPlistEditor.apply(app: app, options: SignOptions(), plan: plan, checkScheme: nil, icon: icon)
            t.check(false, "icon: missing size refused")
        } catch let f as InfoPlistEditor.Failure {
            t.check(f.file == CustomIcon.files[1].name, "icon: missing size refused, file named", f.description)
        }
    }

    // MARK: Install a Copy through the real planner
    do {
        let app = work.appendingPathComponent("copy/YT.app")
        try writePlist(["CFBundleIdentifier": "com.google.ios.youtube", "CFBundleExecutable": "YouTube",
                        "CFBundleDisplayName": "YouTube", "CFBundleShortVersionString": "21.50.4",
                        "BGTaskSchedulerPermittedIdentifiers": ["com.google.ios.youtube.refresh", "com.google.ios.youtube.*"],
                        "CFBundleURLTypes": [["CFBundleURLSchemes": ["youtube", "vnd.youtube"]]]],
                       app.appendingPathComponent("Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.google.ios.youtube.share", "CFBundleExecutable": "Share",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services",
                                        "NSExtensionAttributes": ["WKAppBundleIdentifier": "com.google.ios.youtube.watchkitapp"]]],
                       app.appendingPathComponent("PlugIns/Share.appex/Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.google.ios.youtube.files", "CFBundleExecutable": "Files",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.fileprovider-ui"]],
                       app.appendingPathComponent("PlugIns/Files.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.google.ios.youtube.ek", "CFBundleExecutable": "EK",
                        "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": "com.google.ios.youtube.point"],
                        "WKCompanionAppBundleIdentifier": "com.google.ios.youtube"],
                       app.appendingPathComponent("Extensions/EK.appex/Info.plist"), .xml)
        try writePlist(["EXExtensionPointIdentifier": "com.google.ios.youtube.point"],
                       app.appendingPathComponent("Extensions/P.appexpt/Info.plist"), .xml)
        try fm.createDirectory(at: app.appendingPathComponent("de.lproj"), withIntermediateDirectories: true)
        try Data("\"CFBundleDisplayName\" = \"YouTube\";\n".utf8).write(to: app.appendingPathComponent("de.lproj/InfoPlist.strings"))

        // The editor shows the names from the feed. Removing works with that, the folder or the bundle ID.
        let wildR = try profile("*", push: true)
        for (asked, gone) in [("Share", "PlugIns/Share.appex"), ("Files.appex", "PlugIns/Files.appex"),
                              ("com.google.ios.youtube.ek", "Extensions/EK.appex"), ("PlugIns/Share.appex", "PlugIns/Share.appex")] {
            var r = SignOptions()
            r.removeExtensions = [asked]
            let p = EntitlementPlanner.plan(app: app, profile: wildR, options: r)
            t.check(p.remove.contains(gone) && !p.bundles.contains { $0.relativePath == gone } && p.bundles.count == 3,
                    "extensions: removing \"\(asked)\" removes \(gone) only", "remove \(p.remove), kept \(p.bundles.map(\.relativePath))")
        }
        var none = SignOptions()
        none.removeExtensions = ["YouTube", "Nope"]
        let pn = EntitlementPlanner.plan(app: app, profile: wildR, options: none)
        t.check(pn.bundles.count == 4, "extensions: a name matching nothing (or the app itself) removes nothing", "\(pn.remove)")

        let copy = CopyNaming.next(bundleID: "com.google.ios.youtube", name: "YouTube", taken: [])
        var o = SignOptions()
        o.bundleID = copy.bundleID
        o.displayName = copy.name
        o.secondCopy = true
        o.keepURLSchemes = false
        o.notifications = false
        let wild = try profile("*", push: true)
        let plan = EntitlementPlanner.plan(app: app, profile: wild, options: o)
        let ids = Dictionary(uniqueKeysWithValues: plan.bundles.map { ($0.relativePath, $0.finalID) })
        t.check(ids["/"] == "com.google.ios.youtube.2" && ids["PlugIns/Share.appex"] == "com.google.ios.youtube.2.share"
                && ids["PlugIns/Files.appex"] == "com.google.ios.youtube.2.files" && ids["Extensions/EK.appex"] == "com.google.ios.youtube.2.ek",
                "copy: planner gives every nested bundle the copy's prefix", "\(ids)")
        let kc = plan.bundles.first?.entitlements["keychain-access-groups"] as? [String]
        t.check(kc?.first == "TEAM123456.com.google.ios.youtube.2", "copy: own keychain group first", "\(kc ?? [])")
        let defaults = Set(plan.bundles.map { ($0.entitlements["keychain-access-groups"] as? [String])?.first ?? "none" })
        t.check(defaults == ["TEAM123456.com.google.ios.youtube.2"], "copy: extensions save in the copy's keychain group too", "\(defaults)")
        _ = try InfoPlistEditor.apply(app: app, options: o, plan: plan, checkScheme: "fsck01")
        let main = try readPlist(app.appendingPathComponent("Info.plist")).dict
        t.check(main["CFBundleIdentifier"] as? String == "com.google.ios.youtube.2" && main["CFBundleDisplayName"] as? String == "YouTube 2",
                "copy: main ID and name")
        t.check(main["BGTaskSchedulerPermittedIdentifiers"] as? [String] == ["com.google.ios.youtube.2.refresh", "com.google.ios.youtube.2.*"],
                "copy: BGTaskSchedulerPermittedIdentifiers re-prefixed (wildcard too)", "\(main["BGTaskSchedulerPermittedIdentifiers"] ?? "nil")")
        let schemes = (main["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        t.check(schemes == ["fsck01"], "copy: links left with the original, check scheme kept", "\(schemes)")
        let share = try readPlist(app.appendingPathComponent("PlugIns/Share.appex/Info.plist")).dict
        t.check(share["CFBundleIdentifier"] as? String == "com.google.ios.youtube.2.share"
                && ((share["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any])?["WKAppBundleIdentifier"] as? String
                == "com.google.ios.youtube.2.watchkitapp", "copy: share extension ID and NSExtension WK key")
        let files = try readPlist(app.appendingPathComponent("PlugIns/Files.appex/Info.plist")).dict
        t.check(files["CFBundleIdentifier"] as? String == "com.google.ios.youtube.2.files", "copy: file provider ID")
        let ek = try readPlist(app.appendingPathComponent("Extensions/EK.appex/Info.plist")).dict
        t.check((ek["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String == "com.google.ios.youtube.2.point"
                && ek["WKCompanionAppBundleIdentifier"] as? String == "com.google.ios.youtube.2",
                "copy: ExtensionKit point and WKCompanionAppBundleIdentifier")
        let pt = try readPlist(app.appendingPathComponent("Extensions/P.appexpt/Info.plist")).dict
        t.check(pt["EXExtensionPointIdentifier"] as? String == "com.google.ios.youtube.2.point", "copy: .appexpt point")
        let de = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("de.lproj/InfoPlist.strings")), format: nil) as? [String: String]
        t.check(de?["CFBundleDisplayName"] == "YouTube 2", "localised names: copy's German name is YouTube 2")
    }

    // MARK: The login an app shares with its extensions
    do {
        // Instagram's notification extension. iOS saves to the first group, so that has to be the same one.
        func groups(_ id: String, _ profile: ProvisioningProfile, original: [String]) -> [String] {
            var log: [String] = []
            let got = EntitlementPlanner.entitlements(for: id, original: ["keychain-access-groups": original], profile: profile,
                                                      groupMap: [:], log: &log, label: id, renamed: ("com.ig", "com.ig.2"))
            return got["keychain-access-groups"] as? [String] ?? []
        }
        let theirs = ["OLDTEAM123.platformFamily", "OLDTEAM123.shared"]
        for (kind, id) in [("wildcard", "*"), ("one app ID", "app.shop.1")] {
            let profile = try profile(id)
            let app = groups("com.ig.2", profile, original: theirs), push = groups("com.ig.2.push", profile, original: theirs)
            t.check(app == ["TEAM123456.com.ig.2", "TEAM123456.platformFamily", "TEAM123456.shared"], "keychain: the app's groups, \(kind)", "\(app)")
            t.check(push == app + ["TEAM123456.com.ig.2.push"], "keychain: an extension has the app's first and its own last, \(kind)", "\(push)")
            let silent = groups("com.ig.2.push", profile, original: [])
            t.check(silent == ["TEAM123456.com.ig.2", "TEAM123456.com.ig.2.push"], "keychain: also if it doesn't ask for any, \(kind)", "\(silent)")
        }
        // A profile that only allows other IDs: both get the App ID they're signed with.
        let plist: [String: Any] = ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements":
            ["application-identifier": "TEAM123456.shop.*", "keychain-access-groups": ["TEAM123456.shop.*"]] as [String: Any]]
        let narrow = try ProvisioningProfile(data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        let app = groups("com.ig.2", narrow, original: theirs), push = groups("com.ig.2.push", narrow, original: theirs)
        t.check(app == ["TEAM123456.shop.com.ig.2"] && push == app + ["TEAM123456.shop.com.ig.2.push"],
                "keychain: shared with a profile for other IDs", "\(app) \(push)")
    }

    // MARK: Notifications
    do {
        let push = try profile("*", push: true)
        var log: [String] = []
        let on = EntitlementPlanner.entitlements(for: "com.a", original: ["aps-environment": "production"], profile: push,
                                                 groupMap: [:], log: &log, label: "/")
        let off = EntitlementPlanner.entitlements(for: "com.a", original: ["aps-environment": "production"], profile: push,
                                                  groupMap: [:], log: &log, label: "/", notifications: false)
        t.check(on["aps-environment"] as? String == "production", "notifications: notifications on keeps aps-environment")
        t.check(off["aps-environment"] == nil && log.contains { $0.contains("notifications off") }, "notifications: notifications off strips it, logged")
    }

    // MARK: Wildcards in the profile, and apps whose code states nothing
    do {
        let ents: [String: Any] = [
            "application-identifier": "TEAM123456.*", "keychain-access-groups": ["TEAM123456.*"], "aps-environment": "production",
            "com.apple.developer.icloud-services": "*", "com.apple.developer.associated-domains": "*",
            "com.apple.developer.ubiquity-kvstore-identifier": "TEAM123456.*", "com.apple.developer.siri": true, "inter-app-audio": false,
            "com.apple.developer.networking.networkextension": ["packet-tunnel-provider"], "com.apple.developer.in-app-payments": [String](),
            "com.apple.developer.default-data-protection": "NSFileProtectionComplete",
            "com.apple.security.application-groups": ["group.p.1", "group.p.2"],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: ["Name": "t", "UUID": "u", "TeamIdentifier": ["TEAM123456"], "Entitlements": ents] as [String: Any],
                                                      format: .xml, options: 0)
        let wild = try ProvisioningProfile(data: data)
        var log: [String] = []
        let got = EntitlementPlanner.entitlements(for: "com.new", original: [
            "com.apple.developer.icloud-services": ["CloudKit", "CloudDocuments"], "com.apple.developer.associated-domains": ["applinks:a.com", "webcredentials:*.a.com"],
            "com.apple.developer.ubiquity-kvstore-identifier": "OLDTEAM123.com.old",
        ], profile: wild, groupMap: [:], log: &log, label: "/", renamed: ("com.old", "com.new"))
        t.check(got["com.apple.developer.icloud-services"] as? [String] == ["CloudKit", "CloudDocuments"], "wildcards: the app's own list is signed, not a star", "\(got)")
        t.check(got["com.apple.developer.associated-domains"] as? [String] == ["applinks:a.com", "webcredentials:*.a.com"], "wildcards: every domain the app names is kept", "\(got)")
        t.check(got["com.apple.developer.ubiquity-kvstore-identifier"] as? String == "TEAM123456.com.new", "wildcards: the iCloud store is the app's own, on the new team", "\(got)")

        let assumed = EntitlementPlanner.unstated(profile: wild, bundleID: "com.old")
        t.check(assumed["aps-environment"] as? String == "production" && assumed["com.apple.developer.siri"] as? Bool == true
                && assumed["com.apple.developer.networking.networkextension"] as? [String] == ["packet-tunnel-provider"], "no entitlements: gets what the profile grants", "\(assumed)")
        t.check(assumed["com.apple.developer.icloud-services"] == nil && assumed["com.apple.developer.associated-domains"] == nil && assumed["inter-app-audio"] == nil
                && assumed["com.apple.developer.in-app-payments"] == nil && assumed["com.apple.developer.default-data-protection"] == nil
                && assumed["application-identifier"] == nil, "no entitlements: nothing without a usable value, nothing that changes behaviour", "\(assumed)")
        t.check(assumed["com.apple.developer.ubiquity-kvstore-identifier"] as? String == "TEAM123456.com.old", "no entitlements: an iCloud store of its own")
    }

    // MARK: App Group allocation
    do {
        let pg = (1...5).map { "group.abc123.\($0)" }
        var ledger = AppGroupLedger()
        let yt = ledger.allocate(appGroups: ["group.com.google.ios.youtube"], profileGroups: pg, team: "T", finalID: "com.google.ios.youtube", originalID: "com.google.ios.youtube")
        let wa = ledger.allocate(appGroups: ["group.net.whatsapp.WhatsApp.shared", "group.net.whatsapp.family"], profileGroups: pg, team: "T",
                                 finalID: "net.whatsapp.WhatsApp", originalID: "net.whatsapp.WhatsApp")
        t.check(yt.map == ["group.com.google.ios.youtube": "group.abc123.1"], "app groups: first app takes the first group", "\(yt.map)")
        t.check(Array(wa.map.values) == ["group.abc123.2", "group.abc123.2"], "app groups: an app with several groups gets one of its own for all of them", "\(wa.map)")
        let copy = ledger.allocate(appGroups: ["group.com.google.ios.youtube"], profileGroups: pg, team: "T",
                                   finalID: "com.google.ios.youtube.2", originalID: "com.google.ios.youtube")
        t.check(copy.map["group.com.google.ios.youtube"] == "group.abc123.3", "app groups: the copy gets a different group from its original", "\(copy.map)")
        let again = ledger.allocate(appGroups: ["group.com.google.ios.youtube"], profileGroups: pg, team: "T",
                                    finalID: "COM.google.ios.youtube", originalID: "com.google.ios.youtube")
        t.check(again.map == yt.map, "app groups: an update keeps its group (bundle ID any case)")
        let wa2 = ledger.allocate(appGroups: ["group.net.whatsapp.family", "group.net.whatsapp.WhatsApp.shared", "group.net.whatsapp.new"], profileGroups: pg, team: "T",
                                  finalID: "net.whatsapp.WhatsApp", originalID: "net.whatsapp.WhatsApp")
        t.check(wa2.map.filter { $0.key != "group.net.whatsapp.new" } == wa.map && wa2.map["group.net.whatsapp.new"] == "group.abc123.2",
                "app groups: group order in the app doesn't move groups, and a new one joins them", "\(wa2.map)")
        // Handed out one each by an older FastSign: both stay where the data is.
        var older = AppGroupLedger()
        older.teams = ["T": ["com.old": ["group.a": "group.abc123.4", "group.b": "group.abc123.2"]]]
        let kept = older.allocate(appGroups: ["group.a", "group.b"], profileGroups: pg, team: "T", finalID: "com.old", originalID: "com.old")
        t.check(kept.map == ["group.a": "group.abc123.4", "group.b": "group.abc123.2"], "app groups: an app keeps several it already had", "\(kept.map)")
        let saved = try JSONDecoder().decode(AppGroupLedger.self, from: JSONEncoder().encode(ledger))
        t.check(saved == ledger, "app groups: ledger round-trips through JSON")
        let other = ledger.allocate(appGroups: ["group.x"], profileGroups: pg, team: "OTHER", finalID: "com.x", originalID: "com.x")
        t.check(other.map["group.x"] == "group.abc123.1", "app groups: teams are separate ledgers")
        for (id, group) in [("ph.telegra.Telegraph", "group.tg"), ("com.atebits.Tweetie2", "group.tw")] {
            _ = ledger.allocate(appGroups: [group], profileGroups: pg, team: "T", finalID: id, originalID: id)
        }
        // Every group has an owner now. One is shared, quietly.
        var full = ledger
        let shared = full.allocate(appGroups: ["group.spotify"], profileGroups: pg, team: "T", finalID: "com.spotify.client", originalID: "com.spotify.client")
        t.check(shared.map["group.spotify"] != nil && shared.log.contains { $0.contains("shared with") }, "app groups: out of groups, shares one and logs with whom", "\(shared)")
        // A second copy of YouTube with every group taken: never its original's .1.
        let copy3 = ledger.allocate(appGroups: ["group.com.google.ios.youtube"], profileGroups: pg, team: "T",
                                    finalID: "com.google.ios.youtube.3", originalID: "com.google.ios.youtube")
        t.check(copy3.map["group.com.google.ios.youtube"] != "group.abc123.1", "app groups: out of groups, a copy never shares its original's", "\(copy3.map)")
        let ownGroup = ledger.allocate(appGroups: ["group.abc123.2"], profileGroups: pg, team: "T", finalID: "com.mine", originalID: "com.mine")
        t.check(ownGroup.map == ["group.abc123.2": "group.abc123.2"], "app groups: a group the profile grants as it is keeps its ID")
        t.check(ledger.teams["T"]?["com.mine"] == ["group.abc123.2": "group.abc123.2"], "app groups: one kept under its own ID has an owner too")
        let none = AppGroupLedger().owners(team: "T")
        t.check(none.isEmpty, "app groups: an empty ledger owns nothing")
    }

    // MARK: App Groups through the planner: a copy's plan never reuses the original's groups
    do {
        var ledger = AppGroupLedger()
        _ = ledger.allocate(appGroups: ["group.com.orig"], profileGroups: ["group.p.1", "group.p.2"], team: "TEAM123456",
                            finalID: "com.orig", originalID: "com.orig")
        let app = work.appendingPathComponent("plan-groups/A.app")
        try writePlist(["CFBundleIdentifier": "com.orig", "AppGroup": "group.com.orig"], app.appendingPathComponent("Info.plist"), .xml)
        let p = try profile("*", groups: ["group.p.1", "group.p.2"])
        var o = SignOptions(); o.bundleID = "com.orig.2"
        let plan = EntitlementPlanner.plan(app: app, profile: p, options: o, ledger: ledger)
        t.check(plan.teamID == "TEAM123456", "plan carries the team")
        // There's no executable in here, so it has no app group. Nothing should change.
        t.check(plan.groupLedger == ledger && plan.groupMap.isEmpty, "app groups: no groups asked, ledger untouched")

        // Unsigned, so it says nothing, but its code opens a group.
        let key = "com.apple.security.application-groups"
        func bare(_ id: String, code: String) throws -> URL {
            let app = work.appendingPathComponent("plan-groups/\(id).app")
            try writePlist(["CFBundleIdentifier": id, "CFBundleExecutable": "A"], app.appendingPathComponent("Info.plist"), .xml)
            try Data(code.utf8).write(to: app.appendingPathComponent("A"))
            return app
        }
        func groups(_ plan: SigningPlan) -> [String]? { plan.bundles.first?.entitlements[key] as? [String] }
        let opens = try bare("com.opens", code: "xx\0" + EntitlementPlanner.groupCall + "\0xx")
        let quiet = try bare("com.quiet", code: "nothing about groups")
        t.check(EntitlementPlanner.opensGroup(app: opens, mentions: TweakFixer.mentions) && !EntitlementPlanner.opensGroup(app: quiet, mentions: TweakFixer.mentions),
                "app groups: finds out whether an unsigned app uses one")
        let given = EntitlementPlanner.plan(app: opens, profile: p, options: SignOptions(), ledger: ledger, opensGroup: true)
        t.check(groups(given) == ["group.p.2"], "app groups: an unsigned app that uses one gets a free one", "\(given.log)")
        t.check(EntitlementPlanner.plan(app: opens, profile: p, options: SignOptions(), ledger: given.groupLedger, opensGroup: true).groupMap == given.groupMap,
                "app groups: and keeps it when it's signed again")
        let left = EntitlementPlanner.plan(app: quiet, profile: p, options: SignOptions(), ledger: ledger)
        t.check(groups(left) == nil && left.groupLedger == ledger, "app groups: an unsigned app that doesn't use them doesn't take one", "\(left.log)")
        t.check(groups(EntitlementPlanner.plan(app: opens, profile: try profile("*"), options: SignOptions(), opensGroup: true)) == nil,
                "app groups: nothing to give if the profile has none")
        t.check(groups(EntitlementPlanner.plan(app: opens, profile: p, options: SignOptions(), fillMissing: false, opensGroup: true)) == nil,
                "app groups: our own update isn't given one")
    }

    // MARK: Explicit profile ID, overridden bundle ID, Live Activities / Dynamic Island extensions
    do {
        let app = work.appendingPathComponent("explicit-override/Show.app")
        try writePlist(["CFBundleIdentifier": "com.fastsign.show", "CFBundleExecutable": "Show",
                        "CFBundleDisplayName": "Show", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                        "NSSupportsLiveActivities": true, "NSSupportsLiveActivitiesFrequentUpdates": true],
                       app.appendingPathComponent("Info.plist"), .binary)
        try writePlist(["CFBundleIdentifier": "com.fastsign.show.widget", "CFBundleExecutable": "ShowWidget",
                        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
                       app.appendingPathComponent("PlugIns/ShowWidget.appex/Info.plist"), .xml)
        try writePlist(["CFBundleIdentifier": "com.fastsign.show.share", "CFBundleExecutable": "ShowShare",
                        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                        "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]],
                       app.appendingPathComponent("PlugIns/ShowShare.appex/Info.plist"), .xml)
        let explicit = try profile("app.pinned.profile")
        var o = SignOptions()
        o.bundleID = "com.fastsign.override"
        o.secondCopy = true
        o.displayName = "Override"
        let plan = EntitlementPlanner.plan(app: app, profile: explicit, options: o)
        let ids = Dictionary(uniqueKeysWithValues: plan.bundles.map { ($0.relativePath, $0.finalID) })
        t.check(!explicit.isWildcard && explicit.explicitBundleID == "app.pinned.profile",
                "explicit override: profile is explicit", explicit.applicationIdentifier)
        t.check(plan.remove.isEmpty && plan.bundles.count == 3, "explicit override: every extension is kept", "\(plan.remove) \(ids)")
        t.check(ids["/"] == "com.fastsign.override" && ids["PlugIns/ShowWidget.appex"] == "com.fastsign.override.widget"
                && ids["PlugIns/ShowShare.appex"] == "com.fastsign.override.share",
                "explicit override: main and child IDs use the override prefix", "\(ids)")
        t.check(plan.finalBundleID == "com.fastsign.override" && !ids.values.contains { $0.hasSuffix(".copy") },
                "explicit override: no second copy suffix with secondCopy set", "\(plan.finalBundleID) \(ids)")
        t.check(plan.bundles.allSatisfy { $0.entitlements["application-identifier"] as? String == "TEAM123456.app.pinned.profile" },
                "explicit override: application-identifier stays the profile's explicit ID")
        _ = try InfoPlistEditor.apply(app: app, options: o, plan: plan, checkScheme: nil)
        let main = try readPlist(app.appendingPathComponent("Info.plist")).dict
        let widget = try readPlist(app.appendingPathComponent("PlugIns/ShowWidget.appex/Info.plist")).dict
        let share = try readPlist(app.appendingPathComponent("PlugIns/ShowShare.appex/Info.plist")).dict
        t.check(main["CFBundleIdentifier"] as? String == "com.fastsign.override"
                && main["CFBundleDisplayName"] as? String == "Override"
                && main["NSSupportsLiveActivities"] as? Bool == true
                && main["NSSupportsLiveActivitiesFrequentUpdates"] as? Bool == true,
                "explicit override: main plist keeps Live Activities keys", "\(main)")
        t.check(widget["CFBundleIdentifier"] as? String == "com.fastsign.override.widget"
                && (widget["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
                && share["CFBundleIdentifier"] as? String == "com.fastsign.override.share",
                "explicit override: widget and share plists rewritten, extension points kept", "\(widget) \(share)")
        t.check(fm.fileExists(atPath: app.appendingPathComponent("PlugIns/ShowWidget.appex/Info.plist").path)
                && fm.fileExists(atPath: app.appendingPathComponent("PlugIns/ShowShare.appex/Info.plist").path),
                "explicit override: extension bundles remain on disk")
    }
}
