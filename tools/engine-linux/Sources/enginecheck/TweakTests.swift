import Foundation

// Someone's own tweaks (TweakPackage): reading a .dylib or .deb, and putting it into an app.

private func tar(_ files: [(path: String, bytes: [UInt8])], pax: Bool = false) -> [UInt8] {
    func entry(_ name: String, _ type: Character, _ bytes: [UInt8]) -> [UInt8] {
        func field(_ s: String, _ n: Int) -> [UInt8] { Array((Array(s.utf8) + [UInt8](repeating: 0, count: n)).prefix(n)) }
        let size = String(bytes.count, radix: 8)
        var head = field(name, 100) + field("0000644", 8) + field("0", 8) + field("0", 8)
        head += field(String(repeating: "0", count: 11 - size.count) + size, 12) + field("0", 12) + field("        ", 8)
        head += [type.asciiValue!] + field("", 100) + field("ustar", 6) + field("00", 2)
        head += [UInt8](repeating: 0, count: 512 - head.count)
        return head + bytes + [UInt8](repeating: 0, count: (512 - bytes.count % 512) % 512)
    }
    var out: [UInt8] = []
    for (path, bytes) in files {
        if path.utf8.count > 100 {
            if pax { out += entry("pax", "x", Array("999 mtime=1\n999 path=\(path)\n".utf8)) } else { out += entry("././@LongLink", "L", Array(path.utf8) + [0]) }
        }
        out += entry(path, path.hasSuffix("/") ? "5" : "0", bytes)
    }
    return out + [UInt8](repeating: 0, count: 1024)
}

private func deb(_ parts: [(name: String, bytes: [UInt8])]) -> [UInt8] {
    var out = Array("!<arch>\n".utf8)
    for (name, bytes) in [("debian-binary", Array("2.0\n".utf8))] + parts {
        func field(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
        out += Array((field(name, 16) + field("0", 12) + field("0", 6) + field("0", 6) + field("100644", 8) + field("\(bytes.count)", 10) + "`\n").utf8)
        out += bytes + (bytes.count % 2 == 1 ? [10] : [])
    }
    return out
}

func runTweakTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default
    let root = work.appendingPathComponent("tweaks")
    try? fm.removeItem(at: root)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let substrate = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"

    /// Packs with the real tool. nil if this machine doesn't have it.
    func packed(_ tool: [String], _ bytes: [UInt8]) throws -> [UInt8]? {
        let from = root.appendingPathComponent("pack-in"), to = root.appendingPathComponent("pack-out")
        try Data(bytes).write(to: from)
        _ = fm.createFile(atPath: to.path, contents: nil)
        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        run.arguments = tool + ["-c", from.path]
        run.standardOutput = try FileHandle(forWritingTo: to)
        run.standardError = FileHandle.nullDevice
        try run.run()
        run.waitUntilExit()
        return run.terminationStatus == 0 ? [UInt8](try Data(contentsOf: to)) : nil
    }
    var count = 0
    func save(_ name: String, _ bytes: [UInt8]) throws -> (URL, Result<TweakPackage.Info, TweakPackage.Failure>) {
        count += 1
        let file = root.appendingPathComponent("\(count)-in/\(name)"), folder = root.appendingPathComponent("\(count)-out")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: file)
        do { return (folder, .success(try TweakPackage.save(file, to: folder))) } catch let error as TweakPackage.Failure { return (folder, .failure(error)) }
    }
    func info(_ result: Result<TweakPackage.Info, TweakPackage.Failure>) -> TweakPackage.Info { (try? result.get()) ?? TweakPackage.Info(name: "\(result)") }
    func failure(_ result: Result<TweakPackage.Info, TweakPackage.Failure>) -> TweakPackage.Failure? { if case .failure(let error) = result { error } else { nil } }
    func dylib(loads: [String] = [], weak: [String] = [], id: String = "/Library/MobileSubstrate/DynamicLibraries/T.dylib") -> [UInt8] {
        synthMachO(filetype: MachOEdit.MH_DYLIB, id: id, loads: loads, weak: weak)
    }

    // A plain .dylib.
    let (plain, plainResult) = try save("MyTweak.dylib", dylib(loads: [substrate, "/usr/lib/libobjc.A.dylib", "@rpath/libswiftCore.dylib"]))
    t.check(info(plainResult) == TweakPackage.Info(name: "MyTweak", load: ["Frameworks/MyTweak.dylib"], has: ["MyTweak.dylib"]),
            "tweak: a .dylib that needs Substrate and iOS only", "\(plainResult)")
    t.check(TweakPackage.info(plain) == info(plainResult), "tweak: what we found is saved with it")
    t.check(info(try save("MyTweak.dylib.txt", dylib()).1).load == ["Frameworks/MyTweak.dylib"], "tweak: an ending a chat app added is dropped")
    t.check(info(try save("My.Tweak", dylib()).1).load == ["Frameworks/My.dylib"], "tweak: a library without the ending gets one")
    t.check(info(try save("N.dylib", dylib(loads: ["@rpath/Orion.framework/Orion", "/usr/lib/libcephei.dylib"], weak: ["@rpath/Extra.dylib"])).1).needs
            == ["Orion.framework", "libcephei.dylib"], "tweak: names what it needs, not what it can do without")

    // Refusals leave nothing behind.
    func build(_ platform: UInt32) -> [UInt8] {
        // The first load command turns into LC_BUILD_VERSION.
        var bytes = dylib(loads: ["/usr/lib/libobjc.A.dylib"])
        let load = MachOEdit.command(MachOEdit.LC_LOAD_DYLIB, string: "/usr/lib/libobjc.A.dylib", like: nil, is64: true).bytes
        let at = (0..<bytes.count - load.count).first { Array(bytes[$0..<$0 + load.count]) == load }!
        bytes.replaceSubrange(at..<at + 4, with: MachOEdit.le(MachOEdit.LC_BUILD_VERSION))
        bytes.replaceSubrange(at + 8..<at + 12, with: MachOEdit.le(platform))
        return bytes
    }
    for (what, bytes, wanted) in [
        ("a web page", Array("<!DOCTYPE html><html>not found</html>".utf8), TweakPackage.Failure.notATweak),
        ("an empty file", [], .notATweak),
        ("an app's own program", synthMachO(), .notATweak),
        ("arm64e only", synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2), .notForPhones),
        ("the simulator", build(7), .notForPhones),
        ("a cut-off .deb", Array(deb([("data.tar", tar([("a", [1])]))]).prefix(900)), .damaged),
        ("a .deb without files", deb([("control.tar", tar([]))]), .damaged),
        ("a .deb with only a theme", deb([("data.tar", tar([("./Library/Themes/A.theme/a.png", [1])]))]), .notATweak),
        ("a zstd .deb", deb([("data.tar.zst", [0x28, 0xB5, 0x2F, 0xFD, 0, 0, 0, 0])]), .zstd),
        ("a .deb with a broken archive", deb([("data.tar.gz", [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3, 9, 9, 9, 9])]), .damaged),
    ] {
        let (folder, result) = try save(what.contains("deb") ? "x.deb" : "x.dylib", bytes)
        t.check(failure(result) == wanted && !fm.fileExists(atPath: folder.path), "tweak: refuses \(what)", "\(result)")
    }
    t.check(failure(try save("x.dylib", build(2)).1) == nil, "tweak: built for iOS is fine")
    let fat = synthFat([dylib(), synthMachO(filetype: MachOEdit.MH_DYLIB, sub: 2)])
    t.check(failure(try save("Fat.dylib", fat).1) == nil, "tweak: arm64 and arm64e together is fine")

    // .deb, the way Theos makes them.
    let long = "Library/Application Support/Deb/Deb.bundle/" + String(repeating: "deep/", count: 16) + "pic.png"
    func contents(_ prefix: String) -> [(path: String, bytes: [UInt8])] { [
        (prefix + "Library/MobileSubstrate/DynamicLibraries/", []),
        (prefix + "Library/MobileSubstrate/DynamicLibraries/Deb.dylib", dylib(loads: [substrate, "/usr/lib/libdebhelp.dylib", "@rpath/Orion.framework/Orion"])),
        (prefix + "Library/MobileSubstrate/DynamicLibraries/Deb.plist", Array("{ Filter = { Bundles = ( \"com.example.app\" ); }; }".utf8)),
        (prefix + "usr/lib/libdebhelp.dylib", dylib(id: "/usr/lib/libdebhelp.dylib")),
        (prefix + "Library/Frameworks/Orion.framework/Orion", dylib(id: "@rpath/Orion.framework/Orion")),
        (prefix + "Library/Frameworks/Orion.framework/Info.plist", Array("<plist/>".utf8)),
        (prefix + long, [1, 2, 3]),
        (prefix + "Library/PreferenceBundles/Deb.bundle/Deb", dylib()),
        (prefix + "Library/Application Support/Deb/../../../../escape.bundle/x", [1]),
        (prefix + "usr/bin/debtool", synthMachO()),
    ] }
    let control = tar([("./control", Array("Package: com.example.deb\nName: The Deb Tweak\nVersion: 1\n".utf8))])
    let wanted = ["Deb.bundle/" + String(repeating: "deep/", count: 16) + "pic.png", "Frameworks/Deb.dylib", "Frameworks/Orion.framework/Info.plist",
                  "Frameworks/Orion.framework/Orion", "Frameworks/libdebhelp.dylib", "tweak.json"]
    var debFolder: URL?
    for (what, tool, ending, prefix, pax) in [
        ("plain", [], "", "./", false), ("gzip", ["gzip"], ".gz", "./", false), ("xz", ["xz"], ".xz", "./var/jb/", true),
        ("lzma", ["xz", "--format=lzma"], ".lzma", "", false),
    ] as [(String, [String], String, String, Bool)] {
        let data = tar(contents(prefix), pax: pax)
        guard let data = try tool.isEmpty ? data : packed(tool, data) else { print("skipped: no \(tool[0]) here"); continue }
        let (folder, result) = try save("com.example.deb_1_iphoneos-arm64.deb", deb([("control.tar", control), ("data.tar" + ending + "/", data)]))
        let files = FileTree.list(folder.path).filter { $0.kind == .file }.map(\.rel).sorted()
        t.check(files == wanted, "tweak: \(what) .deb keeps what an app can use", "\(result) \(files)")
        t.check(info(result) == TweakPackage.Info(name: "The Deb Tweak", load: ["Frameworks/Deb.dylib"], has: ["Deb.dylib", "Orion.framework", "libdebhelp.dylib"], apps: ["com.example.app"]),
                "tweak: \(what) .deb read", "\(result)")
        debFolder = folder
    }
    let everywhere = deb([("data.tar", tar([("usr/lib/TweakInject/A.dylib", dylib()), ("usr/lib/TweakInject/A.plist", Array("{ Filter = { Bundles = ( \"com.apple.UIKit\" ); }; }".utf8))]))])
    t.check(info(try save("a.b_1.deb", everywhere).1) == TweakPackage.Info(name: "a.b", load: ["Frameworks/A.dylib"], has: ["A.dylib"]), "tweak: one for every app says nothing about apps")

    // Into an app.
    func app(_ name: String, _ files: [String: [UInt8]]) throws -> URL {
        let app = root.appendingPathComponent(name).appendingPathComponent("Syn.app")
        for (path, bytes) in files {
            let url = app.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: url)
        }
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Syn"], format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        return app
    }
    func loads(_ app: URL, _ path: String) -> [String] { MachOEdit.read(app.appendingPathComponent(path))?.primary?.loads.map { $0.name + ($0.weak ? " weak" : "") } ?? ["unreadable"] }
    func refusal(_ body: () throws -> Void) -> InstallFailure? { do { try body(); return nil } catch { return error as? InstallFailure } }
    let elle = root.appendingPathComponent("elle.dylib")
    try Data(synthMachO(filetype: MachOEdit.MH_DYLIB, id: "/usr/lib/libellekit.dylib")).write(to: elle)
    let system = "/usr/lib/libSystem.B.dylib"

    let a = try app("one", ["Syn": synthMachO(loads: [system])])
    let added = try TweakPackage.add([.init(name: "MyTweak", folder: plain)], to: a)
    let fixed = try TweakFixer.run(app: a, remove: [], elleKit: elle, yours: added.files)
    t.check(loads(a, "Syn") == [system, "@executable_path/Frameworks/MyTweak.dylib weak"], "tweak: the app loads it, after its own", "\(loads(a, "Syn"))")
    t.check(loads(a, "Frameworks/MyTweak.dylib").first == TweakFixer.elleKitInstallName && fm.fileExists(atPath: a.appendingPathComponent(TweakFixer.elleKitBinary).path),
            "tweak: gets ElleKit", "\(fixed.log)")
    t.check(!fm.fileExists(atPath: a.appendingPathComponent("tweak.json").path) && !fm.fileExists(atPath: a.appendingPathComponent("Frameworks/tweak.json").path), "tweak: our notes stay out of the app")

    if let debFolder {
        let b = try app("deb", ["Syn": synthMachO(loads: [system])])
        let added = try TweakPackage.add([.init(name: "Deb", folder: debFolder)], to: b)
        let problem = refusal { _ = try TweakFixer.run(app: b, remove: [], elleKit: elle, yours: added.files) }
        t.check(problem == nil && loads(b, "Frameworks/Deb.dylib") == [TweakFixer.elleKitInstallName, "@executable_path/Frameworks/libdebhelp.dylib", "@rpath/Orion.framework/Orion"],
                "tweak: a .deb's own libraries are found in the app", "\(problem?.reason ?? "") \(loads(b, "Frameworks/Deb.dylib"))")
        t.check(loads(b, "Syn").count == 2 && fm.fileExists(atPath: b.appendingPathComponent(wanted[0]).path), "tweak: only the tweak is loaded, its pictures are there")
    }

    // One the app already had: yours takes its place, wherever it is.
    let c = try app("twice", ["Syn": synthMachO(loads: ["@executable_path/MyTweak.dylib"]), "MyTweak.dylib": dylib(), "PlugIns/E.appex/MyTweak.dylib": [7]])
    let replaced = try TweakPackage.add([.init(name: "MyTweak", folder: plain)], to: c)
    t.check(loads(c, "Syn") == ["@executable_path/MyTweak.dylib"] && replaced.files == ["MyTweak.dylib"] && loads(c, "MyTweak.dylib").count == 3
            && !fm.fileExists(atPath: c.appendingPathComponent("Frameworks/MyTweak.dylib").path) && fm.contents(atPath: c.appendingPathComponent("PlugIns/E.appex/MyTweak.dylib").path) == Data([7]),
            "tweak: replaces the app's own copy instead of loading two", "\(loads(c, "Syn")) \(replaced.log)")

    // Needs something that isn't there, and then it is.
    let needy = try save("Needy.dylib", dylib(loads: ["@rpath/libhelp.dylib", "/usr/lib/libcephei.dylib"])).0
    let help = try save("libhelp.dylib", dylib()).0, cephei = try save("libcephei.dylib", dylib()).0
    let d = try app("needy", ["Syn": synthMachO(loads: [system])])
    let dAdded = try TweakPackage.add([.init(name: "Needy", folder: needy)], to: d)
    let missing = refusal { _ = try TweakFixer.run(app: d, remove: [], elleKit: elle, yours: dAdded.files) }
    t.check(missing?.title == "Needy needs another file" && missing?.action == "Customise", "tweak: stops if something it needs is missing", "\(String(describing: missing))")
    let e = try app("helped", ["Syn": synthMachO(loads: [system])])
    let eAdded = try TweakPackage.add([.init(name: "Needy", folder: needy), .init(name: "Help", folder: help), .init(name: "Cephei", folder: cephei)], to: e)
    let helped = refusal { _ = try TweakFixer.run(app: e, remove: [], elleKit: elle, yours: eAdded.files) }
    t.check(helped == nil && loads(e, "Frameworks/Needy.dylib").last == "@executable_path/Frameworks/libcephei.dylib", "tweak: another tweak can bring what it needs", "\(helped?.reason ?? "")")

    let full = try app("full", ["Syn": synthMachO(lcPad: 40, loads: [system])])
    t.check(refusal { _ = try TweakPackage.add([.init(name: "MyTweak", folder: plain)], to: full) }?.reason.contains("no room") == true, "tweak: says so if the app has no room")
    t.check(refusal { _ = try TweakPackage.add([.init(name: "Gone", folder: root.appendingPathComponent("nowhere"))], to: a) }?.reason == "Gone is missing. Add it again in Customise.", "tweak: a deleted one is named")

    // The ones that come with FastSign.
    for ready in ReadyTweak.allCases {
        let folder = TweakPackage.folder(ready.id), app = try app("ready", ["Syn": synthMachO(loads: [system])])
        let own = TweakPackage.info(folder), file = MachOEdit.read(folder.appendingPathComponent(own?.load.first ?? ""))
        t.check(own?.name == ready.rawValue && file?.primary?.isForPhones == true && file?.primary?.isArm64 == true && own?.needs == [], "ready tweak: \(ready.rawValue) is here and needs nothing", folder.path)
        let copied = root.appendingPathComponent("ready-again")
        t.check((try? TweakPackage.save(folder.appendingPathComponent(own?.load.first ?? ""), to: copied)) == own, "ready tweak: its notes are what we'd find in it")
        let added = try TweakPackage.add([.init(name: ready.rawValue, folder: folder)], to: app)
        _ = try TweakFixer.run(app: app, remove: [], elleKit: elle, yours: added.files)
        t.check(loads(app, "Syn").last == "@executable_path/Frameworks/\(ready.rawValue).dylib weak"
                && !fm.fileExists(atPath: app.appendingPathComponent(TweakFixer.elleKitBinary).path), "ready tweak: loaded, without ElleKit", "\(loads(app, "Syn"))")
    }
    func picker(_ certificate: String?) -> Bool { ReadyTweak.needsFilePicker(bundleID: "com.a.b", applicationIdentifier: certificate, team: "TEAM123456") }
    t.check(picker("TEAM123456.com.other") && picker(nil) && picker("TEAM123456.com.a.B"), "file picker: needed when the certificate is for another ID")
    t.check(!picker("TEAM123456.com.a.b") && !picker("TEAM123456.*") && !picker("TEAM123456.com.a.*"), "file picker: not for its own ID or a wildcard")

    // What Clear app files counts and deletes.
    let kept = root.appendingPathComponent("storage")
    for (path, bytes) in [("a/one.ipa", 3000), ("b/c/two.ipa", 500)] {
        let file = kept.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: file)
    }
    t.check(LibraryStorage.size(of: [kept, root.appendingPathComponent("nothing-here")]) == 3500, "storage: every file, however deep")
    LibraryStorage.pruneImports(kept)
    t.check(LibraryStorage.size(of: [kept]) == 0 && fm.fileExists(atPath: kept.path), "storage: all of it goes")

    // Saved with the app, and older saves still open.
    var options = SignOptions()
    options.tweaks = [AddedTweak(id: "1", name: "A", file: "A.dylib", on: false)]
    t.check(try JSONDecoder().decode(SignOptions.self, from: JSONEncoder().encode(options)) == options && options.isCustomised, "tweak: remembered with the app")
    t.check(try JSONDecoder().decode(SignOptions.self, from: Data("{\"secondCopy\":false}".utf8)).tweaks.isEmpty, "tweak: older saves have none")
}
