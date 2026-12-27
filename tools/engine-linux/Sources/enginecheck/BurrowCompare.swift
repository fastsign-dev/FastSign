import Foundation

// enginecheck burrow-compare P12 PASSWORD PROFILE WORKDIR SAME_IPA_PY OPTIONS IPA...
//
// Signs every IPA with Burrow and with zsign, and compares every byte. If one refuses an app, the other should too.
// Needs the frozen clock from tools/corpus-check/fixtime, or the times in the signature are different.
//
// OPTIONS, with commas: a number for random Customise options, "plain", "ellekit=PATH", "tweak=PATH" (a .dylib or
// .deb), or "ahead" (sign ahead, then again).

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private func randomOptions(_ seed: UInt64, ipa: URL, icons: URL) -> (SignOptions, URL?) {
    var rng = Seeded(state: seed &* 7919 &+ UInt64(ipa.lastPathComponent.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF }))
    var options = SignOptions()
    func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &rng) < percent }
    if chance(40) { options.bundleID = ["com.example.other", "a.b", "com.Example.UPPER-case.x9"].randomElement(using: &rng) }
    if chance(40) { options.displayName = ["Renamed", "Ünïcødé & <b> \"q\" 'a' 🚀", "  spaced  ", "日本語アプリ"].randomElement(using: &rng) }
    options.secondCopy = chance(20)
    if chance(30) { options.version = ["9.9.9", "1.0-beta", "2"].randomElement(using: &rng) }
    options.fileSharing = chance(25)
    options.proMotion = chance(25)
    options.gameMode = chance(25)
    options.liquidGlassOff = chance(25)
    options.keepURLSchemes = !chance(25)
    options.notifications = !chance(25)
    if chance(50) {
        // Some extensions the app really has, by any name the app might use, and one that isn't there.
        var names = Set<String>()
        for entry in (try? ZipReader(url: ipa).entries) ?? [] {
            let parts = entry.name.split(separator: "/").map(String.init)
            if let index = parts.firstIndex(where: { $0.hasSuffix(".appex") }), index > 1 {
                names.insert(parts[2...index].joined(separator: "/"))
                names.insert(parts[index])
                names.insert((parts[index] as NSString).deletingPathExtension)
            }
        }
        options.removeExtensions = names.sorted().filter { _ in chance(25) }
        if chance(20) { options.removeExtensions.append("NotThere") }
    }
    return (options, chance(30) ? icons : nil)
}

private func signingInput(p12: URL, password: String, profile profileURL: URL, work: URL) throws -> SignPipeline.Input {
    let profile = try ProvisioningProfile(data: Data(contentsOf: profileURL))
    let id = try ZS.openP12(p12, password: password)
    let cert = Certificate(id: id.sha256, name: id.commonName, teamID: profile.teamID, teamName: profile.teamName,
                           kind: profile.kind(leafCommonName: id.commonName), applicationIdentifier: profile.applicationIdentifier,
                           expires: min(profile.expiration, id.notAfter), deviceCount: profile.devices.count, includesThisDevice: nil,
                           grantedEntitlements: profile.entitlements.keys.sorted(), appGroups: profile.appGroups, revoked: nil, checkedAt: nil)
    return SignPipeline.Input(ipa: work, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
                              profileURL: profileURL, profile: profile, options: SignOptions(), checkScheme: "fsck07")
}

func runBurrowCompare(_ args: [String]) throws -> Int32 {
    let p12 = URL(fileURLWithPath: args[0]), password = args[1], profileURL = URL(fileURLWithPath: args[2])
    let work = URL(fileURLWithPath: args[3]), script = args[4]
    let words = args[5].split(separator: ",").map(String.init)
    let fm = FileManager.default
    let baseInput = try signingInput(p12: p12, password: password, profile: profileURL, work: work)
    BurrowSigner.keepSlack = true
    try? fm.removeItem(at: work)
    let icons = work.appendingPathComponent("icon")
    try fm.createDirectory(at: icons, withIntermediateDirectories: true)
    for file in CustomIcon.files { try Data("png \(file.name)".utf8).write(to: icons.appendingPathComponent(file.name)) }

    var same = 0, refused = 0, left = 0, bad = 0
    for path in args.dropFirst(6) {
        let ipa = URL(fileURLWithPath: path), name = ipa.deletingPathExtension().lastPathComponent
        var input = baseInput
        input.ipa = ipa
        for word in words {
            if let seed = UInt64(word) { (input.options, input.icon) = randomOptions(seed, ipa: ipa, icons: icons) }
            if word.hasPrefix("tweak=") {
                let file = URL(fileURLWithPath: String(word.dropFirst(6))), folder = work.appendingPathComponent("tweak-" + file.lastPathComponent)
                if !fm.fileExists(atPath: folder.path) { _ = try TweakPackage.save(file, to: folder) }
                input.tweaks.append(.init(name: file.lastPathComponent, folder: folder))
            }
            if word.hasPrefix("ellekit=") { input.elleKit = URL(fileURLWithPath: String(word.dropFirst(8))) }
        }
        func attempt(_ burrow: Bool) -> (Result<SignPipeline.Output, InstallFailure>, [String], URL) {
            var input = input
            input.work = work.appendingPathComponent(burrow ? "burrow" : "classic")
            input.burrow = burrow
            try? fm.createDirectory(at: input.work, withIntermediateDirectories: true)
            let lines = LineBox()
            if burrow, words.contains("ahead") { BurrowDesk.shared.signAhead(input) }
            do { return (.success(try SignPipeline.run(input, report: { _ in }, log: { lines.add($0) })), lines.all, input.work) }
            catch let failure as InstallFailure { return (.failure(failure), lines.all, input.work) }
            catch { return (.failure(InstallFailure(title: "?", reason: "\(error)", action: nil, log: "")), lines.all, input.work) }
        }
        let (burrow, burrowLog, burrowWork) = attempt(true)
        let (classic, classicLog, classicWork) = attempt(false)
        defer { try? fm.removeItem(at: burrowWork); try? fm.removeItem(at: classicWork) }
        func complain(_ what: String) { bad += 1; print("DIFFERENT \(name): \(what)\n    options: \(input.options)\n    " + burrowLog.joined(separator: "\n    ")) }
        let ourLines = burrowLog.filter { !$0.hasPrefix("Burrow:") }
        switch (burrow, classic) {
        case let (.failure(a), .failure(b)):
            if a.title == b.title, a.reason == b.reason { refused += 1; print("refused   \(name): \(b.reason)") } else { complain("refusals \(a.reason) / \(b.reason)") }
        case let (.failure(a), .success): complain("only burrow refused: \(a.reason) \(a.log)")
        case let (.success(a), .failure(b)):
            if case .burrow = a.signed { complain("only classic refused: \(b.reason) \(b.log)") } else { complain("classic refused the second time only: \(b.reason)") }
        case let (.success(a), .success(b)):
            guard case .burrow(let app) = a.signed else {
                left += 1
                print("left      \(name): \(burrowLog.first { $0.contains("left to the classic") } ?? "?")")
                continue
            }
            do { try app.waitForCheck() } catch { complain("check failed: \(error)"); continue }
            guard case .zip(let zip) = b.signed else { complain("classic made no zip"); continue }
            let classicLines = classicLog.filter { line in !["Space plan", "Unzipped in", "Signed in", "Verified ", "zsign"].contains { line.hasPrefix($0) } }
            if ourLines != classicLines { complain("log lines: \(ourLines) / \(classicLines)"); continue }
            if a.bundleID != b.bundleID || a.version != b.version || a.build != b.build || a.name != b.name || a.notes != b.notes
                || a.groupLedger != b.groupLedger || a.riskyEntitlements != b.riskyEntitlements { complain("output fields"); continue }
            // What the signing screen says was signed.
            if app.files != b.files || app.files == 0 { complain("file counts \(app.files) / \(b.files)"); continue }
            // Through read(), as the server sends it, not write().
            let ours = burrowWork.appendingPathComponent("burrow.ipa")
            _ = fm.createFile(atPath: ours.path, contents: nil)
            let out = try FileHandle(forWritingTo: ours)
            var at: Int64 = 0
            while at < app.size {
                let chunk = try app.read(at: at, count: 256 << 10)
                try out.write(contentsOf: chunk)
                at += Int64(chunk.count)
            }
            try out.close()
            let compare = Process()
            compare.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            compare.arguments = ["python3", "-I", script, zip.path, ours.path]
            let pipe = Pipe()
            compare.standardOutput = pipe
            try compare.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            compare.waitUntilExit()
            if compare.terminationStatus == 0 {
                same += 1
                print("same      \(name): \(text.trimmingCharacters(in: .whitespacesAndNewlines)), \(burrowLog.last ?? "")")
            } else { complain(text) }
        }
    }
    print("\(same) the same, \(refused) refused by both, \(left) left to classic, \(bad) DIFFERENT")
    return bad == 0 ? 0 : 1
}

// enginecheck burrow-bench P12 PASSWORD PROFILE WORKDIR IPA...
//
// Milliseconds from tapping Get until iOS can have the app. cold: never opened before. open: hashed already, but you've
// just changed an option. ahead: signed while you were looking at the page. The last one is zsign.
func runBurrowBench(_ args: [String]) throws -> Int32 {
    let p12 = URL(fileURLWithPath: args[0]), password = args[1], profileURL = URL(fileURLWithPath: args[2])
    let work = URL(fileURLWithPath: args[3])
    let fm = FileManager.default
    let baseInput = try signingInput(p12: p12, password: password, profile: profileURL, work: work)
    let classicToo = !args.contains("--no-classic")
    print("app\tcold\tcold+signed\tcold+checked\topen\topen+signed\topen+checked\tahead\tclassic\tdetails open\tdetails cold\tcheck cold")
    for path in args.dropFirst(4) where !path.hasPrefix("--") {
        let ipa = URL(fileURLWithPath: path), name = ipa.deletingPathExtension().lastPathComponent
        var input = baseInput
        input.ipa = ipa
        input.elleKit = args.first { $0.hasPrefix("--ellekit=") }.map { URL(fileURLWithPath: String($0.dropFirst(10))) }
        input.burrow = true
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let lines = LineBox()
        func timed(_ body: () throws -> Void) rethrows -> Double { let t = Date(); try body(); return Date().timeIntervalSince(t) * 1000 }
        func run(_ input: SignPipeline.Input) throws -> BurrowApp? {
            let out = try SignPipeline.run(input, report: { _ in }, log: { lines.add($0) })
            if case .burrow(let app) = out.signed { return app }
            return nil
        }
        BurrowDesk.shared.clear()
        var app: BurrowApp?
        var cells: [Double] = []
        cells.append(try timed { app = try run(input) })
        guard app != nil else { print("\(name)\tleft to classic: \(lines.all.first { $0.contains("left to") } ?? "")"); continue }
        // The last byte leaves only after the check, so finishing is timed on its own.
        cells.append(try cells[0] + timed { try app!.waitUntilSigned() })
        cells.append(try cells[1] + timed { try app!.waitForCheck() })
        let cold = lines.all.filter { $0.hasPrefix("Burrow: ") }.joined(separator: " | ") + "\t" + (app!.checkNote ?? "")
        var opens: [(Double, Double, Double)] = []
        for round in 0..<5 {
            input.options.displayName = "Round \(round)"
            var ready = 0.0
            ready = try timed { app = try run(input) }
            let signed = try ready + timed { try app!.waitUntilSigned() }
            opens.append((ready, signed, try signed + timed { try app!.waitForCheck() }))
        }
        let best = opens.sorted { $0.2 < $1.2 }[2]
        cells += [best.0, best.1, best.2]
        let detail = lines.all.last { $0.hasPrefix("Burrow: stand-in") } ?? ""
        BurrowDesk.shared.signAhead(input)
        cells.append(try timed { app = try run(input) })
        app = nil
        if classicToo {
            input.burrow = false
            cells.append(try timed { _ = try SignPipeline.run(input, report: { _ in }, log: { _ in }) })
        }
        print(name + "\t" + cells.map { String(format: "%.1f", $0) }.joined(separator: "\t") + "\t" + detail + "\t" + cold)
    }
    let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
    print(status.split(separator: "\n").filter { $0.hasPrefix("VmHWM") || $0.hasPrefix("RssAnon") }.joined(separator: "  "))
    return 0
}

// enginecheck burrow-steps PROFILE WORKDIR IPA
//
// How long each planning step takes in ms, three times.
func runBurrowSteps(_ args: [String]) throws -> Int32 {
    let profile = try ProvisioningProfile(data: Data(contentsOf: URL(fileURLWithPath: args[0])))
    let work = URL(fileURLWithPath: args[1])
    let source = try BurrowSource(ipa: URL(fileURLWithPath: args[2]), identity: nil)
    try source.waitUntilHashed()
    for round in 0..<3 {
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var cells: [String] = []
        func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let t = Date(); let value = try body()
            cells.append("\(name) \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000))")
            return value
        }
        let tree = try timed("tree") { try BurrowTree(source: source, folder: work.appendingPathComponent("t")) }
        let app = timed("find") { AppInspector.findApp(in: tree.folder)! }
        _ = try timed("hygiene") { try BundleHygiene.clean(app: app) }
        _ = try timed("facts") { try AppInspector.signingFacts(app: app) }
        var options = SignOptions()
        options.displayName = "Round \(round)"
        let plan = timed("plan") { EntitlementPlanner.plan(app: app, profile: profile, options: options) }
        _ = try timed("plists") { try InfoPlistEditor.apply(app: app, options: options, plan: plan, checkScheme: "fsck07", icon: nil, selfUpdate: nil) }
        _ = try timed("versions") { try BundleHygiene.fillVersions(app: app, remove: plan.remove) }
        _ = try timed("tweaks") { try TweakFixer.run(app: app, remove: plan.remove, elleKit: args.count > 3 ? URL(fileURLWithPath: args[3]) : nil) }
        print(cells.joined(separator: "  "))
    }
    return 0
}

// enginecheck burrow-desk P12 PASSWORD PROFILE WORKDIR IPA_A IPA_B
//
// Burrow signs while you're still on the page. This checks we never use that for something else: other options, another
// file in the same place, a file that changed, or several asking at once. Needs the frozen clock too.
func runBurrowDesk(_ args: [String]) throws -> Int32 {
    let work = URL(fileURLWithPath: args[3]), fm = FileManager.default
    var base = try signingInput(p12: URL(fileURLWithPath: args[0]), password: args[1], profile: URL(fileURLWithPath: args[2]), work: work)
    base.burrow = true
    try? fm.removeItem(at: work)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    let ipa = work.appendingPathComponent("app.ipa")
    func put(_ index: Int) throws {
        let side = work.appendingPathComponent("side")
        try fm.copyItem(at: URL(fileURLWithPath: args[index]), to: side)
        _ = rename(side.path, ipa.path)
    }
    try put(4)
    base.ipa = ipa
    var failures = 0
    func expect(_ ok: Bool, _ what: String) { print("\(ok ? "ok  " : "FAIL") desk: \(what)"); if !ok { failures += 1 } }

    struct Result { var app: BurrowApp?, reused: Bool, output: SignPipeline.Output, log: [String] }
    @Sendable func sign(_ input: SignPipeline.Input) throws -> Result {
        let lines = LineBox()
        let output = try SignPipeline.run(input, report: { _ in }, log: { lines.add($0) })
        guard case .burrow(let app) = output.signed else { return Result(app: nil, reused: false, output: output, log: lines.all) }
        return Result(app: app, reused: lines.all.contains { $0.contains("signed ahead") }, output: output, log: lines.all)
    }
    @Sendable func bytes(_ app: BurrowApp) throws -> Data {
        var data = Data()
        while Int64(data.count) < app.size { data += try app.read(at: Int64(data.count), count: 1 << 20) }
        return data
    }

    // Signed ahead, then tapped with the same options.
    BurrowDesk.shared.signAhead(base)
    let first = try sign(base)
    expect(first.app != nil && first.reused, "a tap after signing ahead uses what is ready")
    let reference = try bytes(first.app!)
    let again = try sign(base)
    expect(try again.reused && bytes(again.app!) == reference, "a second tap gets the same app")
    BurrowDesk.shared.clear()
    let fresh = try sign(base)
    let freshBytes = try bytes(fresh.app!)
    expect(!fresh.reused && freshBytes == reference, "after clearing it is signed again, byte for byte the same")
    expect(fresh.log.filter { !$0.hasPrefix("Burrow:") } == first.log.filter { !$0.hasPrefix("Burrow:") }, "the log says the same either way")

    // Anything that goes into the app makes it another app.
    let library = work.appendingPathComponent("Desk.dylib"), tweak = work.appendingPathComponent("desk-tweak")
    try Data(synthMachO(filetype: MachOEdit.MH_DYLIB)).write(to: library)
    _ = try TweakPackage.save(library, to: tweak)
    let changes: [(String, (inout SignPipeline.Input) -> Void)] = [
        ("name", { $0.options.displayName = "Other" }), ("bundle ID", { $0.options.bundleID = "com.example.desk" }),
        ("second copy", { $0.options.secondCopy = true }), ("version", { $0.options.version = "7.7" }),
        ("file sharing", { $0.options.fileSharing = true }), ("removed extension", { $0.options.removeExtensions = ["Nope"] }),
        ("check scheme", { $0.checkScheme = "fsck08" }), ("no check scheme", { $0.checkScheme = nil }),
        ("App Group ledger", { $0.groupLedger.teams = ["T": ["a": ["b": "c"]]] }),
        ("ElleKit", { $0.elleKit = URL(fileURLWithPath: "/nowhere") }),
        ("tweak", { $0.tweaks = [.init(name: "Desk", folder: tweak)] }),
    ]
    for (name, change) in changes {
        BurrowDesk.shared.signAhead(base)
        var other = base
        change(&other)
        expect(try !sign(other).reused, "a different \(name) is signed anew")
    }

    // Change the options while it's still signing. Only the last ones count.
    var late = 0, wrong = 0
    for round in 0..<20 {
        var last = base
        last.options.displayName = "Typed \(round)"
        let group = DispatchGroup()
        for (delay, name) in [(0, "T"), (8_000, "Ty")] {
            var typing = base
            typing.options.displayName = "\(name) \(round)"
            let input = typing
            DispatchQueue.global().async(group: group) { usleep(UInt32(delay)); BurrowDesk.shared.signAhead(input) }
        }
        usleep(UInt32(12_000 + round * 2_000))
        BurrowDesk.shared.signAhead(last)
        group.wait()
        let tapped = try sign(last)
        if !tapped.reused { late += 1 }
        if tapped.output.name != "Typed \(round)" { wrong += 1 }
    }
    expect(late == 0 && wrong == 0, "the last of several quick changes is signed ahead (\(late) of 20 weren't, \(wrong) wrong)")

    // Another file at the same path, then the first one again.
    BurrowDesk.shared.signAhead(base)
    try put(5)
    let swapped = try sign(base)
    expect(try !swapped.reused && swapped.app != nil && bytes(swapped.app!) != reference, "another IPA at the same path is another app")
    try put(4)
    expect(try bytes(sign(base).app!) == reference, "and back again")
    // An app that is still being served outlives the file and the desk.
    let kept = try sign(base).app!
    BurrowDesk.shared.close(ipa)
    try fm.removeItem(at: ipa)
    expect(try bytes(kept) == reference, "an app can still be read after its IPA is deleted")
    expect((try? sign(base)) == nil, "an IPA that is gone is refused")
    try put(4)

    // Everyone at once: pages opening, options changing, taps, readers, memory warnings.
    let group = DispatchGroup(), bad = LineBox()
    var wanted: [Int: Data] = [:]
    func variant(_ n: Int) -> SignPipeline.Input { var input = base; if n > 0 { input.options.displayName = "Name \(n)" }; return input }
    for n in 0..<3 { BurrowDesk.shared.clear(); wanted[n] = try bytes(sign(variant(n)).app!) }
    let results = wanted
    for thread in 0..<8 {
        let inputs = (0..<3).map(variant)
        DispatchQueue.global().async(group: group) {
            var rng = Seeded(state: UInt64(thread))
            for _ in 0..<40 {
                let n = Int.random(in: 0..<3, using: &rng)
                do {
                    switch Int.random(in: 0..<10, using: &rng) {
                    case 0: BurrowDesk.shared.clear()
                    case 1: BurrowDesk.shared.close(inputs[0].ipa)
                    case 2...4: BurrowDesk.shared.signAhead(inputs[n])
                    default:
                        guard let app = try sign(inputs[n]).app else { bad.add("left to classic"); continue }
                        let want = results[n]!
                        if Int.random(in: 0..<3, using: &rng) == 0 { if try bytes(app) != want { bad.add("different bytes") } }
                        for _ in 0..<20 {
                            let at = Int.random(in: 0..<want.count, using: &rng), count = min(want.count - at, Int.random(in: 1...300_000, using: &rng))
                            if try app.read(at: Int64(at), count: count) != want[at..<(at + count)] { bad.add("different range") }
                        }
                    }
                } catch { bad.add("\(error)") }
            }
        }
    }
    group.wait()
    expect(bad.all.isEmpty, "8 threads at once: \(bad.all.first ?? "every byte right")")

    // Letting go of an app stops its check, which is not a failure, and frees it.
    BurrowDesk.shared.clear()
    weak var gone: BurrowApp?
    var letGo = true
    for _ in 0..<20 {
        gone = try sign(base).app
        BurrowDesk.shared.clear()
        letGo = letGo && gone == nil
    }
    expect(letGo, "an app nobody wants is let go while its check runs")
    expect(!BurrowDesk.shared.distrusted, "and that says nothing about the signer")

    // Damage the file after it's been hashed. None of it may go out, and the next tap uses zsign.
    BurrowDesk.shared.clear()
    let source = try BurrowDesk.shared.open(ipa)
    try source.waitUntilHashed()
    // The stamp stays the same, or it would simply be another app.
    var before = stat()
    stat(ipa.path, &before)
    let handle = try FileHandle(forUpdating: ipa)
    let size = try handle.seekToEnd()
    var offset: UInt64 = 5000
    while offset + 5000 < size { try handle.seek(toOffset: offset); try handle.write(contentsOf: Data([0xAA, 0x55, 0xAA])); offset += 9973 }
    try handle.close()
    let times = [before.st_atim, before.st_mtim]
    utimensat(AT_FDCWD, ipa.path, times, 0)
    let broken = try? sign(base)
    if let app = broken?.app {
        expect((try? app.waitForCheck()) == nil, "damage after hashing fails the check")
        expect((try? app.read(at: app.size - 1, count: 1)) == nil, "and the end of the app never leaves")
        expect(BurrowDesk.shared.distrusted, "and nothing more is signed this way")
    } else { expect(true, "damage after hashing is noticed before signing") }
    BurrowDesk.shared.distrust()
    try put(4)
    let off = try sign(base)
    expect(off.app == nil && off.log.contains { $0.contains("off until FastSign restarts") }, "after a failed check the classic way signs")
    print(failures == 0 ? "all passed" : "\(failures) FAILED")
    return failures == 0 ? 0 : 1
}
