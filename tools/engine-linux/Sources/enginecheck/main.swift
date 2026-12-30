import Foundation

// enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--whole ID] [--copy] [--vzip] [--tamper]
// [--ellekit DYLIB] [--tweak DYLIB_OR_DEB]
// enginecheck tests WORKDIR
let args = CommandLine.arguments
func runManifestAndDiagnosisTests() -> Int32 {
    let t = TestRun()
    typealias M = ManifestEndpoint
    // Manifest version sanitising: always satisfies the Worker's VERSION rule, else "1.0".
    t.check(M.sanitiseManifestVersion("1.2.3") == "1.2.3", "manifest version: normal kept")
    t.check(M.sanitiseManifestVersion("  2.0.1  ") == "2.0.1", "manifest version: trimmed")
    t.check(M.sanitiseManifestVersion("8.2.4 Beta") == "8.2.4 Beta", "manifest version: letters and space allowed")
    t.check(M.sanitiseManifestVersion("1.0~beta8") == "1.0~beta8", "manifest version: tilde allowed")
    t.check(M.sanitiseManifestVersion("1.2.3 (45)") == "1.2.3 (45)", "manifest version: parentheses allowed")
    t.check(M.sanitiseManifestVersion("360.0_0.34.0") == "360.0_0.34.0", "manifest version: underscore kept")
    t.check(M.sanitiseManifestVersion("1.0/2") == "1.0", "manifest version: slash falls back to 1.0")
    t.check(M.sanitiseManifestVersion("") == "1.0", "manifest version: empty falls back to 1.0")
    t.check(M.sanitiseManifestVersion("   \n\t") == "1.0", "manifest version: whitespace falls back to 1.0")
    t.check(M.sanitiseManifestVersion("<bad>") == "1.0", "manifest version: angle brackets fall back to 1.0")
    t.check(M.sanitiseManifestVersion(".1") == "1.0", "manifest version: must start with a letter or digit")
    t.check(M.sanitiseManifestVersion(String(repeating: "9", count: 64)) == String(repeating: "9", count: 64),
            "manifest version: 64 characters kept")
    t.check(M.sanitiseManifestVersion(String(repeating: "9", count: 65)) == "1.0",
            "manifest version: over 64 characters falls back to 1.0")

    // Titles for iOS: no invisible characters, no line breaks, 64 characters at most.
    t.check(M.sanitiseManifestTitle("YouTube") == "YouTube", "manifest title: normal kept")
    t.check(M.sanitiseManifestTitle("Caf\u{E9} \u{1F680}") == "Caf\u{E9} \u{1F680}", "manifest title: letters and emoji kept")
    t.check(M.sanitiseManifestTitle("  Line\nBreak\tTab  ") == "Line Break Tab", "manifest title: newlines and tabs become spaces")
    t.check(M.sanitiseManifestTitle("App\u{202E}Name\u{200E}\u{0}") == "AppName",
            "manifest title: bidi format and control characters stripped")
    t.check(M.sanitiseManifestTitle("A\r\nB") == "A  B" || M.sanitiseManifestTitle("A\r\nB") == "A B",
            "manifest title: CRLF becomes spaces")
    let long = String(repeating: "A", count: 100)
    t.check(M.sanitiseManifestTitle(long) == String(repeating: "A", count: 64), "manifest title: clamped to 64")
    t.check(M.sanitiseManifestTitle("") == "App", "manifest title: empty becomes App")
    t.check(M.sanitiseManifestTitle(" \n\t\u{202E} ") == "App", "manifest title: only control or whitespace becomes App")
    let cleaned = M.sanitiseManifestTitle("Bad\u{0007}\u{202A}Name\nHere")
    t.check(!cleaned.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format },
            "manifest title: output has no control or format characters", cleaned)

    // You replaced your own app on the certificate's ID, and iOS allows that. So don't blame the ID.
    typealias F = InstallDiagnosis.Facts
    func top(_ f: F) -> InstallDiagnosis.Cause { InstallDiagnosis.verdict(f).cause }
    let authorisedSameTeam = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "AAAAAAAAAA",
                               replacing: true, kind: .adHoc, developerModeOn: true,
                               usesCertificateID: true, replacingCertificateApp: true)
    let authorisedVerdict = InstallDiagnosis.verdict(authorisedSameTeam)
    t.check(authorisedVerdict.cause == .unexplained, "diagnosis: authorised same-team cert-ID replace is unexplained",
            "\(authorisedVerdict.cause)")
    t.check(!authorisedVerdict.action.contains("certificate ID") && !authorisedVerdict.action.contains("Use certificate ID"),
            "diagnosis: authorised same-team cert-ID replace never suggests turning it off", authorisedVerdict.action)
    let authorisedUnknownTeam = F(moment: .refused, signingTeam: "AAAAAAAAAA",
                                  replacing: true, kind: .adHoc, developerModeOn: true,
                                  usesCertificateID: true, replacingCertificateApp: true)
    let unknownVerdict = InstallDiagnosis.verdict(authorisedUnknownTeam)
    t.check(unknownVerdict.cause == .unexplained, "diagnosis: authorised replace with no team evidence stays unexplained",
            "\(unknownVerdict.cause)")
    let authorisedOtherTeam = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "BBBBBBBBBB",
                                replacing: true, kind: .adHoc, developerModeOn: true,
                                usesCertificateID: true, replacingCertificateApp: true)
    let otherVerdict = InstallDiagnosis.verdict(authorisedOtherTeam)
    t.check(otherVerdict.cause == .otherTeam && otherVerdict.action.contains("Turn off Use certificate ID"),
            "diagnosis: authorised replace with a real other-team copy still reports the conflict", otherVerdict.action)
    let unauthorisedSameTeam = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "AAAAAAAAAA",
                                 replacing: true, kind: .adHoc, developerModeOn: true, usesCertificateID: true)
    t.check(top(unauthorisedSameTeam) == .certificateIDInUse,
            "diagnosis: unauthorised same-team cert-ID replace keeps conflict guidance")
    let unknownCopy = F(moment: .refused, signingTeam: "AAAAAAAAAA", replacing: true,
                        kind: .adHoc, developerModeOn: true, usesCertificateID: true)
    let unknownCopyVerdict = InstallDiagnosis.verdict(unknownCopy)
    t.check(unknownCopyVerdict.cause == .maybeOtherTeam
            && unknownCopyVerdict.action.contains("Turn off Use certificate ID"),
            "diagnosis: unauthorised unknown copy keeps conflict guidance", unknownCopyVerdict.action)
    let ordinary = F(moment: .refused, signingTeam: "AAAAAAAAAA", installedTeam: "AAAAAAAAAA",
                     replacing: true, kind: .adHoc, developerModeOn: true)
    t.check(top(ordinary) == .unexplained, "diagnosis: ordinary same-team replace stays unexplained")

    // How long signing took. Hashing before it counts, waiting in between doesn't, and nothing counts twice.
    let zero = Date(timeIntervalSince1970: 1000)
    func took(_ hashing: (Double, Double), _ signing: (Double, Double)) -> Double {
        SignTime.seconds(hashing: .init(from: zero + hashing.0, to: zero + hashing.1), signing: .init(from: zero + signing.0, to: zero + signing.1))
    }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }
    t.check(near(took((0.1, 0.4), (0, 0.5)), 0.5), "sign time: a download counts from its last byte")
    t.check(near(took((0, 0.3), (5, 5.1)), 0.4), "sign time: signed ahead of the tap counts the hashing, not the wait")
    t.check(near(took((0, 2), (1.5, 2.2)), 2.2), "sign time: tapped while it was still hashing")

    print("\(t.count - t.failures)/\(t.count) manifest and diagnosis checks passed")
    return t.failures == 0 ? 0 : 1
}
if args.count == 3, args[1] == "tests" {
    let extra = runManifestAndDiagnosisTests()
    let base = try runTests(work: URL(fileURLWithPath: args[2]))
    exit(extra == 0 && base == 0 ? 0 : 1)
}
if args.count == 3, args[1] == "dns" { exit(runNexRevokeDNSMock(args[2])) }
if args.count >= 9, args[1] == "burrow-compare" { exit(try runBurrowCompare(Array(args.dropFirst(2)))) }
if args.count >= 8, args[1] == "burrow-desk" {
    let code = try runBurrowDesk(Array(args.dropFirst(2)))
    fflush(nil)
    _exit(code)    // as the app does: threads may still be at work
}
if args.count >= 7, args[1] == "burrow-bench" { exit(try runBurrowBench(Array(args.dropFirst(2)))) }
if args.count >= 5, args[1] == "burrow-steps" { exit(try runBurrowSteps(Array(args.dropFirst(2)))) }
if args.count >= 3, args[1] == "report" {   // enginecheck report FOLDER: what Copy Log gives for records pulled from a phone
    let all = AttemptStore(folder: URL(fileURLWithPath: args[2])).all()
    for attempt in all { print(AttemptReport.text(attempt, recent: all, salt: "tool") + "\n") }
    exit(0)
}
if args.count >= 3, args[1] == "tweakfix" {   // enginecheck tweakfix APPDIR...: tweak fixes on unpacked .app folders (edits them)
    var status: Int32 = 0
    for path in args.dropFirst(2) {
        print("== \(path)")
        do {
            let result = try TweakFixer.run(app: URL(fileURLWithPath: path), remove: [])
            result.log.forEach { print("log: \($0)") }
            result.notes.forEach { print("note: \($0)") }
            print("changed: \(result.changed.joined(separator: ", "))")
        } catch let refusal as InstallFailure {
            print("REFUSED: \(refusal.title): \(refusal.reason) [\(refusal.log)]"); status = 1
        }
    }
    exit(status)
}
if args.count >= 3, args[1] == "space" {   // enginecheck space IPA...: the space plan, TSV in bytes
    print("ipa\tI\tU\tZ\tL\tpeak_download\tpeak_local\tpeak_download_vzip")
    for path in args.dropFirst(2) {
        var plan = try SpacePlan.measure(ipa: URL(fileURLWithPath: path), keepsIPA: false)
        plan.virtualZip = false
        let downloadPeak = plan.peak
        plan.keepsIPA = true
        let localPeak = plan.peak
        plan.keepsIPA = false; plan.virtualZip = true
        print("\(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)\t\(plan.ipa)\t\(plan.unpacked)\t\(plan.zipped)\t\(plan.largestMachO)\t\(downloadPeak)\t\(localPeak)\t\(plan.peak)")
    }
    exit(0)
}
guard args.count >= 6 else {
    print("usage: enginecheck IPA P12 PASSWORD PROFILE WORKDIR [--expect-id ID] [--id ID] [--name NAME] [--whole ID] [--copy] [--vzip] [--tamper] [--ellekit DYLIB] [--tweak DYLIB_OR_DEB]")
    exit(2)
}
let ipa = URL(fileURLWithPath: args[1]), p12 = URL(fileURLWithPath: args[2]), password = args[3]
let profileURL = URL(fileURLWithPath: args[4]), work = URL(fileURLWithPath: args[5])
let expectID = args.firstIndex(of: "--expect-id").map { args[$0 + 1] }
let tamper = args.contains("--tamper")
var options = SignOptions()
options.bundleID = args.firstIndex(of: "--id").map { args[$0 + 1] }
options.displayName = args.firstIndex(of: "--name").map { args[$0 + 1] }
options.secondCopy = args.contains("--copy")
if args.contains("--vzip") { UserDefaults.standard.set(true, forKey: VirtualZip.defaultsKey) }

try? FileManager.default.removeItem(at: work)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

let profile = try ProvisioningProfile(data: Data(contentsOf: profileURL))
let id = try ZS.openP12(p12, password: password)
print("profile: \(profile.name) \(profile.applicationIdentifier) wildcard=\(profile.isWildcard) kind=\(profile.kind(leafCommonName: id.commonName)) groups=\(profile.appGroups)")
print("leaf in profile: \(profile.contains(certificateDER: id.leafDER))")

let cert = Certificate(id: id.sha256, name: id.commonName, teamID: profile.teamID, teamName: profile.teamName,
                       kind: profile.kind(leafCommonName: id.commonName), applicationIdentifier: profile.applicationIdentifier,
                       expires: min(profile.expiration, id.notAfter), deviceCount: profile.devices.count, includesThisDevice: nil,
                       grantedEntitlements: profile.entitlements.keys.sorted(), appGroups: profile.appGroups, revoked: nil, checkedAt: nil)

let startedAt = Date()
do {
    var input = SignPipeline.Input(ipa: ipa, deleteIPAAfterUnzip: false, work: work, certificate: cert, p12: p12, password: password,
                                   profileURL: profileURL, profile: profile, options: options, checkScheme: "fsck07")
    if let i = args.firstIndex(of: "--whole") { input.whole = [args[i + 1].lowercased()] }   // keeps its whole App ID
    if let i = args.firstIndex(of: "--ellekit") { input.elleKit = URL(fileURLWithPath: args[i + 1]) }   // FastSign's ElleKit copy
    if let i = args.firstIndex(of: "--tweak") {
        let file = URL(fileURLWithPath: args[i + 1]), folder = input.work.appendingPathComponent("tweak")
        input.tweaks = [.init(name: try TweakPackage.save(file, to: folder).name, folder: folder)]
    }
    input.burrow = args.contains("--burrow")
    let out = try SignPipeline.run(
        input,
        report: { print("stage: \($0)") },
        log: { print("log: \($0)") })
    print(String(format: "OK %@ %@ (%@) %lld bytes, sign %.2f s, total %.2f s", out.bundleID, out.version, out.build,
                 out.sizeBytes, out.signSeconds, Date().timeIntervalSince(startedAt)))
    if let expectID, out.bundleID != expectID { print("FAIL: bundle ID \(out.bundleID) != \(expectID)"); exit(1) }
    let signedIPA: URL
    switch out.signed {
    case .zip(let url):
        signedIPA = url
    case .folder(let folder):
        // Materialise the virtual zip in 1 MB reads, then check 200 random ranges against the file.
        let started = Date()
        let body = try VirtualZipBody(folder: folder)
        let built = Date().timeIntervalSince(started)
        signedIPA = work.appendingPathComponent("vzip.ipa")
        FileManager.default.createFile(atPath: signedIPA.path, contents: nil)
        let output = try FileHandle(forWritingTo: signedIPA)
        var offset: Int64 = 0
        while offset < body.size {
            let chunk = try body.read(at: offset, count: 1 << 20)
            try output.write(contentsOf: chunk)
            offset += Int64(chunk.count)
        }
        try output.close()
        let whole = try FileHandle(forReadingFrom: signedIPA)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let start = Int64.random(in: 0..<body.size, using: &rng)
            let count = Int.random(in: 1...(1 << 20), using: &rng)
            try whole.seek(toOffset: UInt64(start))
            let want = try whole.read(upToCount: count) ?? Data()
            if try body.read(at: start, count: count) != want { print("FAIL: vzip range \(start)+\(count) differs"); exit(1) }
        }
        try whole.close()
        print(String(format: "vzip: %lld bytes, %d entries, index and CRCs %.2f s, 200 ranges match", body.size, body.entries.count, built))
        try ZS.zip(folder: folder, to: work.appendingPathComponent("zs.ipa"), level: 0)   // the reference, for cmp
    case .burrow(let app):
        try app.waitForCheck()
        print("burrow: \(app.checkNote ?? "")")
        signedIPA = work.appendingPathComponent("burrow.ipa")
        try app.write(to: signedIPA)
    }

    // Re-open the signed IPA and check what we promised.
    let check = work.appendingPathComponent("check")
    try ZS.unzip(signedIPA, to: check, ipa: true)
    guard let app = AppInspector.findApp(in: check) else { print("FAIL: no app"); exit(1) }
    let info = (try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil)) as! [String: Any]
    let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    print("schemes: \(schemes)  plugins: \((try? FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent("PlugIns").path)) ?? [])")
    let insp = try AppInspector.inspect(app: app)
    print("inspect: \(insp.name) \(insp.bundleID) min \(insp.minimumOS) encrypted=\(insp.encrypted) ext=\(insp.extensions) injected=\(insp.injectedLibraries) icon=\(insp.iconPNG?.count ?? 0)B")
    try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("reverify: \($0)") })
    if tamper {
        // Change a file, then add one. Both have to fail. Put it back and it's fine again.
        let fm = FileManager.default
        var resource: URL?
        if let files = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let file as URL in files where !file.path.contains("_CodeSignature") && !["Info.plist", "PkgInfo", ".DS_Store", "embedded.mobileprovision"].contains(file.lastPathComponent) {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true, (1...(1 << 20)).contains(values.fileSize ?? 0), !ZS.isMachO(file) { resource = file; break }
            }
        }
        if let resource {
            let original = try Data(contentsOf: resource)
            var changed = original
            changed[changed.count / 2] ^= 0x01
            try changed.write(to: resource)
            do {
                try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { _ in })
                print("FAIL: changed resource passed verification"); exit(1)
            } catch let failure as InstallFailure { print("tamper caught (resource): \(failure.reason)") }
            try original.write(to: resource)
        } else { print("tamper (resource): no plain sealed resource in this app, skipped") }
        let extra = app.appendingPathComponent("unsealed.txt")
        try Data("x".utf8).write(to: extra)
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { _ in })
            print("FAIL: unsealed file passed verification"); exit(1)
        } catch let failure as InstallFailure { print("tamper caught (extra file): \(failure.reason)") }
        try fm.removeItem(at: extra)
        try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print("restored: \($0)") })
        let exe = app.appendingPathComponent(info["CFBundleExecutable"] as! String)
        let handle = try FileHandle(forUpdating: exe)
        try handle.seek(toOffset: 0x4000 + 17)
        try handle.write(contentsOf: Data([0x5a]))
        try handle.close()
        do {
            try SignPipeline.verify(app: app, expected: [:], profile: profile, log: { print($0) })
            print("FAIL: tampered binary passed verification"); exit(1)
        } catch let failure as InstallFailure {
            print("tamper caught (executable): \(failure.title): \(failure.reason)")
        }
    }
} catch let failure as InstallFailure {
    print("FAILED: \(failure.title): \(failure.reason) [\(failure.action ?? "")]\n\(failure.log)")
    exit(1)
}
