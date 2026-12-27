import Foundation

// certcheck FIXTURES [--real DIR]
//
// Tries every way of adding a certificate, with the files from gen-fixtures.py. --real tries a real one (cert.p12,
// cert.mobileprovision, password.txt) and only prints what passed. Never a name, password or key.

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: certcheck FIXTURES [--real DIR]"); exit(2) }
let fixtures = URL(fileURLWithPath: args[1])
let realDir = args.firstIndex(of: "--real").map { URL(fileURLWithPath: args[$0 + 1]) }

func load(_ name: String) -> Data {
    guard let data = try? Data(contentsOf: fixtures.appendingPathComponent(name)) else { fatalError("missing fixture \(name)") }
    return data
}
let rootPEM = String(decoding: load("root.pem"), as: UTF8.self)
let thisUDID = String(decoding: load("THIS_UDID"), as: UTF8.self)
let here = DeviceContext(ownDevices: [thisUDID])

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0
func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
    if ok { passed += 1 } else { failed += 1; print("FAIL \(what) \(detail())") }
}

struct Run {
    var analysis: CertificateIntake.Analysis
    var decision: CertificateIntake.Decision
}

func intake(_ names: [String], typed: String? = nil, device: DeviceContext = here,
            revocation: [String: CertificateIntake.Revocation] = [:], choice: String? = nil, skipLocked: Bool = false,
            extra: [IntakeFile] = [], links: [String] = [], known: [String] = []) -> Run {
    let files = names.map { IntakeFile(path: $0, data: load($0)) } + extra
    let inputs = CertificateIntake.gather(files, linkPasswords: links)
    let analysis = CertificateIntake.analyse(inputs, typed: typed, known: known, exportPassword: "export-test",
                                             trustRootPEM: rootPEM)
    let context = CertificateIntake.Context(now: Date(), device: device, revocation: revocation)
    return Run(analysis: analysis, decision: CertificateIntake.decide(analysis, context, choice: choice, skipLocked: skipLocked))
}

func describe(_ decision: CertificateIntake.Decision) -> String {
    switch decision {
    case .ready(let pair, let found, let notes, let alts):
        "ready(\(pair.identity.info.commonName) / \(pair.profile.profile.name), pw=\(found.password?.rawValue ?? "-"), notes=\(notes.map(\.kind.rawValue)), alts=\(alts.count))"
    case .choose(let candidates, _): "choose(\(candidates.map(\.name)))"
    case .problem(let problem): "problem(\(problem.kind.rawValue): \(problem.message) | \(problem.fix) | file=\(problem.file ?? "-") canSkip=\(problem.canSkip))"
    }
}

@discardableResult
func expectReady(_ name: String, _ run: Run, cn: String? = nil, profile: String? = nil,
                 password: CertificateImportFound.PasswordSource? = nil, kind: Certificate.Kind? = nil,
                 alternatives: Int? = nil, note: CertificateImportNote.Kind? = nil, noNote: CertificateImportNote.Kind? = nil,
                 includes: Bool?? = nil) -> CertificateIntake.Pair? {
    guard case .ready(let pair, let found, let notes, let alts) = run.decision else {
        check(false, name, describe(run.decision)); return nil
    }
    var ok = true
    if let cn, !pair.identity.info.commonName.contains(cn) { ok = false }
    if let profile, pair.profile.profile.name != profile { ok = false }
    if let password, found.password != password { ok = false }
    if let kind, pair.profile.profile.kind(leafCommonName: pair.identity.info.commonName) != kind { ok = false }
    if let alternatives, alts.count != alternatives { ok = false }
    if let note, !notes.contains(where: { $0.kind == note }) { ok = false }
    if let noNote, notes.contains(where: { $0.kind == noNote }) { ok = false }
    if let includes, here.includes(pair.profile.profile) != includes { ok = false }
    check(ok, name, describe(run.decision))
    // We save every certificate again with our own password and modern encryption. Can we open that?
    if case .opened = CertCrypto.open(pair.identity.p12, password: "export-test", exportPassword: "x") {} else {
        check(false, name + " re-export opens")
    }
    return pair
}

func expectProblem(_ name: String, _ run: Run, _ kind: CertificateImportProblem.Kind, canSkip: Bool? = nil,
                   contains: String? = nil, hasCandidate: Bool? = nil, holder: String? = nil) {
    guard case .problem(let problem) = run.decision else { check(false, name, describe(run.decision)); return }
    var ok = problem.kind == kind
    if let canSkip, problem.canSkip != canSkip { ok = false }
    // The one the problem is about, so the empty pass can show a name. nil if we don't know.
    if let hasCandidate, (problem.candidate != nil) != hasCandidate { ok = false }
    if let holder, problem.candidate?.name != holder { ok = false }
    if let contains, !(problem.message + " " + problem.fix).contains(contains) { ok = false }
    // House style: no em dashes, nothing empty.
    if (problem.title + problem.message + problem.fix).contains("\u{2014}") || problem.title.isEmpty || problem.message.isEmpty || problem.fix.isEmpty { ok = false }
    check(ok, name, describe(run.decision))
}

// MARK: Single files and pairs

expectReady("p12 + profile, common password", intake(["distA_1.p12", "adhocA.mobileprovision"]),
            cn: "Test Seller A", password: .common, kind: .adHoc, note: .passwordFound, includes: .some(true))
expectProblem("p12 alone asks for the profile", intake(["distA_1.p12"]), .needsProfile, contains: "distA_1.p12")
expectProblem("profile alone asks for the p12", intake(["adhocA.mobileprovision"]), .needsP12, contains: ".p12")
expectProblem("locked p12 asks for password", intake(["distA_locked.p12", "adhocA.mobileprovision"]), .needsPassword,
              canSkip: false, hasCandidate: false)
expectProblem("wrong typed password", intake(["distA_locked.p12", "adhocA.mobileprovision"], typed: "nope"), .wrongPassword)
expectReady("right typed password", intake(["distA_locked.p12", "adhocA.mobileprovision"], typed: "zq9-unknown"),
            password: .typed)
expectProblem("locked p12 alone still asks for the profile", intake(["distA_locked.p12"]), .needsProfile)
expectReady("legacy RC2-40 p12", intake(["distA_rc2.p12", "adhocA.mobileprovision"], typed: "rc2-secret"), password: .typed)
expectReady("legacy 3DES p12", intake(["distA_3des.p12", "adhocA.mobileprovision"], typed: "3des-secret"))
expectReady("empty password, development", intake(["devA_empty.p12", "devA.mobileprovision"]), kind: .development,
            noNote: .passwordFound)
expectReady("p12 without its chain", intake(["distA_nochain.p12", "adhocA.mobileprovision"]))
expectReady("enterprise profile", intake(["distA_1.p12", "entA.mobileprovision"]), kind: .enterprise, includes: .some(true))
expectReady("profile with two certificates", intake(["distA_1.p12", "twoCerts.mobileprovision"]))
expectReady("lower-case UDID in profile", intake(["distA_1.p12", "adhocA_lower.mobileprovision"]), includes: .some(true))
expectReady("PEM key + certificate", intake(["distA_bundle.pem", "adhocA.mobileprovision"]))
expectProblem("encrypted PEM asks for password", intake(["distA_enc.pem", "adhocA.mobileprovision"]), .needsPassword)
expectReady("encrypted PEM with password", intake(["distA_enc.pem", "adhocA.mobileprovision"], typed: "pem-secret"))
expectReady("base64 p12 in a text file", intake(["distA_p12_base64.txt", "adhocA.mobileprovision"]))
expectReady("password from a link", intake(["distA_locked.p12", "adhocA.mobileprovision"], links: ["zq9-unknown"]),
            password: .link)
expectReady("longest profile wins", intake(["distA_1.p12", "adhocA.mobileprovision", "adhocA_longer.mobileprovision"]),
            profile: "adhocA_longer", alternatives: 1)

// MARK: What's wrong with the pair

expectProblem("p12 and profile don't match", intake(["distB_1.p12", "adhocA.mobileprovision"]), .mismatch,
              contains: "different certificate")
expectProblem("renewed certificate (same key)", intake(["distA_1.p12", "renewedA.mobileprovision"]), .mismatch,
              contains: "older or newer copy")
expectProblem("this iPhone not in profile", intake(["distA_1.p12", "excludedA.mobileprovision"]), .deviceNotIncluded,
              contains: "won't install here")
expectProblem("holder: a blocked pair names its holder", intake(["distA_1.p12", "excludedA.mobileprovision"]), .deviceNotIncluded,
              holder: "Test Seller A")
expectProblem("App Store profile", intake(["distA_1.p12", "storeA.mobileprovision"]), .appStoreProfile)
expectProblem("macOS profile", intake(["distA_1.p12", "macA.mobileprovision"]), .wrongPlatform, contains: "OSX")
expectProblem("unsigned profile", intake(["distA_1.p12", "unsignedA.mobileprovision"]), .profileNotFromApple)
expectProblem("expired certificate", intake(["expired_1.p12", "expired.mobileprovision"]), .certificateExpired,
              contains: "expired on")
expectProblem("expired profile, live certificate", intake(["distA_1.p12", "expiredProfileA.mobileprovision"]),
              .profileExpired, contains: "still valid")
expectProblem("not yet valid", intake(["notyet_1.p12", "notyet.mobileprovision"]), .notYetValid)
let distASHA = ZS.certInfo(load("distA.cer"))!.sha256
let revokedAt = Date(timeIntervalSince1970: 1_780_000_000)
expectProblem("revoked", intake(["distA_1.p12", "adhocA.mobileprovision"],
                                revocation: [distASHA: .init(revoked: true, revokedAt: revokedAt)]), .revoked,
              contains: "revoked this certificate on")
expectReady("not revoked: no revocation note",
            intake(["distA_1.p12", "adhocA.mobileprovision"], revocation: [distASHA: .init(revoked: false)]),
            noNote: .revocationNotChecked)
expectReady("revocation unknown never blocks", intake(["distA_1.p12", "adhocA.mobileprovision"]),
            note: .revocationNotChecked)
expectReady("device unknown never blocks", intake(["distA_1.p12", "excludedA.mobileprovision"], device: .unknown),
            note: .deviceNotChecked)
expectReady("expires soon note", intake(["soon_1.p12", "soon.mobileprovision"]), note: .expiresSoon)
expectReady("single app ID profile imports without a warning", intake(["distA_1.p12", "explicitA.mobileprovision"]))

// MARK: Broken files

expectProblem("cert-only p12", intake(["certonly.p12", "adhocA.mobileprovision"]), .certificateWithoutKey)
expectProblem("key doesn't match its certificate", intake(["mismatch.p12", "adhocA.mobileprovision"]), .damagedP12)
expectProblem("random bytes named .p12", intake(["garbage.p12", "adhocA.mobileprovision"]), .damagedP12)
expectProblem("random bytes named .mobileprovision", intake(["distA_1.p12", "garbage.mobileprovision"]), .damagedProfile)
expectProblem("a photo", intake(["photo.jpg"]), .notACertificate)
expectProblem("too large .p12",
              intake([], extra: [IntakeFile(path: "huge.p12", data: Data(count: 600 << 10)),
                                 IntakeFile(path: "a.mobileprovision", data: load("adhocA.mobileprovision"))]),
              .tooLarge, contains: "huge.p12")

// MARK: ZIPs

expectReady("seller ZIP: dist + dev + password.txt + junk",
            intake(["seller.zip"]), cn: "iPhone Distribution", password: .file, kind: .adHoc, alternatives: 1,
            note: .otherPairs)
expectReady("nested ZIP", intake(["nested.zip"]), cn: "iPhone Distribution", password: .file)
expectReady(".esigncert (a ZIP)", intake(["pack.esigncert"]), password: .file)
expectReady("RC2 pack, password in pw.txt", intake(["rc2_pack.zip"]), password: .file)
expectReady("password in folder name", intake(["folder_hint.zip"]), password: .file)
expectProblem("encrypted ZIP", intake(["encrypted.zip"]), .encryptedZip)
expectProblem("ZIP with only a profile", intake(["profile_only.zip"]), .needsP12)
expectProblem("ZIP with only a p12", intake(["p12_only.zip"]), .needsProfile)
expectProblem("ZIP with nothing useful", intake(["junk.zip"]), .notACertificate)
expectProblem("mismatched ZIP", intake(["mismatch.zip"]), .mismatch)
expectProblem("cut-short ZIP", intake(["truncated.zip"]), .damagedZip)
expectProblem(".cer and profile", intake(["cer_only.zip"]), .certificateWithoutKey, contains: ".cer")
expectReady("duplicates collapse", intake(["duplicates.zip"]), alternatives: 0)
expectReady("ZIP + the p12 added again", intake(["seller.zip", "distA_1.p12"]), cn: "iPhone Distribution")

let two = intake(["two_sellers.zip"])
if case .choose(let candidates, _) = two.decision {
    check(candidates.count == 2 && candidates.filter(\.recommended).count == 1, "two sellers: choose", describe(two.decision))
    let other = candidates.first { !$0.recommended }!
    expectReady("two sellers: pick the other", intake(["two_sellers.zip"], choice: other.id), cn: other.commonName)
    // A ZIP with several certificates: use the best one, and keep the other as an extra.
    let context = CertificateIntake.Context(now: Date(), device: here, revocation: [:])
    let rec = candidates.first { $0.recommended }!
    if case .ready(let pair, _, _, _) = intake(["two_sellers.zip"], choice: rec.id).decision {
        let extras = CertificateIntake.extras(two.analysis, context, besides: pair)
        check(extras.count == 1 && extras[0].identity.info.commonName == other.commonName, "two sellers: the other is an extra",
              "\(extras.map(\.identity.info.commonName))")
    } else { check(false, "two sellers: recommended ready") }
} else { check(false, "two sellers: choose", describe(two.decision)) }
if case .ready(let pair, _, _, _) = intake(["duplicates.zip"]).decision {
    check(CertificateIntake.extras(intake(["duplicates.zip"]).analysis, .init(now: Date(), device: here, revocation: [:]),
                                   besides: pair).isEmpty, "duplicates: no extras")
}
if case .ready(let pair, _, _, _) = intake(["locked_dist.zip"], skipLocked: true).decision {
    check(CertificateIntake.extras(intake(["locked_dist.zip"], skipLocked: true).analysis,
                                   .init(now: Date(), device: here, revocation: [:]), besides: pair).isEmpty,
          "locked dist: a locked .p12 is never an extra")
}
check(CertificateIntake.alsoAddedNote(1).text == "Also added 1 more certificate from these files." &&
      CertificateIntake.alsoAddedNote(3).text == "Also added 3 more certificates from these files.", "also added note")

expectProblem("locked dist next to a dev pair", intake(["locked_dist.zip"]), .needsPassword, canSkip: true,
              contains: "may be a better certificate")
expectProblem("holder: canSkip names the pair it would use", intake(["locked_dist.zip"]), .needsPassword, canSkip: true,
              hasCandidate: true)
expectReady("locked dist skipped", intake(["locked_dist.zip"], skipLocked: true), kind: .development)
expectReady("locked dist with password", intake(["locked_dist.zip"], typed: "zq9-unknown"), kind: .adHoc)

expectReady("dev wins when dist leaves this iPhone out", intake(["device_split.zip"]), kind: .development, alternatives: 1)
expectReady("device unknown: dist wins", intake(["device_split.zip"], device: .unknown), cn: "Distribution")

// MARK: Folders (one picker takes folders, read like a ZIP by IntakeFolder)

do {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("certcheck-folders-\(getpid())")
    try? fm.removeItem(at: tmp)
    func put(_ rel: String, _ data: Data) throws {
        let url = tmp.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    // What people really get sent: a locked .p12 in a folder called "Pass zq9-unknown", its profile, a note, a photo,
    // some junk, a hidden file, a symlink out of there, and a copy that's too deep to count.
    try put("Alex certs/Pass zq9-unknown/dist.p12", load("distA_locked.p12"))
    try put("Alex certs/adhoc.mobileprovision", load("adhocA.mobileprovision"))
    try put("Alex certs/readme.txt", Data("Thanks for your order".utf8))
    try put("Alex certs/.DS_Store", Data("junk".utf8))
    try put("Alex certs/__MACOSX/._dist.p12", Data("junk".utf8))
    try put("Alex certs/photo.jpg", Data(count: 3 << 20))
    try put("Alex certs/.hidden/other.p12", load("distA_1.p12"))
    try put("Alex certs/a/b/c/d/e/deep.p12", load("distA_1.p12"))
    try put("outside/secret.p12", load("distA_1.p12"))
    try fm.createSymbolicLink(at: tmp.appendingPathComponent("Alex certs/link"),
                              withDestinationURL: tmp.appendingPathComponent("outside"))
    let seller = IntakeFolder.read(tmp.appendingPathComponent("Alex certs"))
    let names = seller.map(\.path)
    check(names == ["Alex certs/adhoc.mobileprovision", "Alex certs/Pass zq9-unknown/dist.p12", "Alex certs/readme.txt"],
          "folder: wanted files only, in order", "\(names)")
    expectReady("folder: password from its folder name", intake([], extra: seller), cn: "Test Seller A",
                password: .file, kind: .adHoc)

    // A folder with only the profile, plus the locked .p12 and the password note, all picked at once.
    try put("Profile only/adhoc.mobileprovision", load("adhocA.mobileprovision"))
    let mixed = IntakeFolder.read(tmp.appendingPathComponent("Profile only"))
        + [IntakeFile(path: "dist.p12", data: load("distA_locked.p12")),
           IntakeFile(path: "password.txt", data: Data("Password: zq9-unknown\n".utf8))]
    expectReady("folder + loose .p12 + password note", intake([], extra: mixed), password: .file)

    // A folder and a ZIP together. The ZIP has its own certificate and note.
    let withZip = IntakeFolder.read(tmp.appendingPathComponent("Profile only"))
        + [IntakeFile(path: "seller.zip", data: load("seller.zip"))]
    expectReady("folder + ZIP", intake([], extra: withZip), password: .file)

    // A folder with only the .p12: still asks for the profile, naming the file.
    try put("P12 only/dist.p12", load("distA_1.p12"))
    expectProblem("folder with only a .p12 asks for the profile",
                  intake([], extra: IntakeFolder.read(tmp.appendingPathComponent("P12 only"))), .needsProfile)

    // Nothing useful (only the too-deep copy and a photo): not a certificate.
    try put("Holiday/photo.jpg", Data(count: 3 << 20))
    try put("Holiday/1/2/3/4/5/cert.p12", load("distA_1.p12"))
    let holiday = IntakeFolder.read(tmp.appendingPathComponent("Holiday"))
    check(holiday.isEmpty, "folder: too deep and photos skipped", "\(holiday.map(\.path))")
    try? fm.removeItem(at: tmp)
} catch { check(false, "folders", "\(error)") }

// MARK: Device context

do {
    let profile = try ProvisioningProfile(data: load("adhocA.mobileprovision"))   // THIS + OTHER
    let other = "00008030-0000000000000002"
    check(DeviceContext(ownDevices: [thisUDID, other]).includes(profile) == true, "own list subset")
    check(DeviceContext(ownDevices: ["X1", "X2"]).includes(profile) == false, "own list disjoint")
    check(DeviceContext(ownDevices: [thisUDID, "X2"]).includes(profile) == nil, "own list partial overlap")
    check(DeviceContext(ownDevices: [thisUDID.lowercased()]).includes(profile) == true, "case-insensitive")
    check(DeviceContext.unknown.includes(profile) == nil, "unknown device")
    // Which iPhones it could be: three on its own list, then two from an install, then one.
    let own = [thisUDID, other, "00008101-00000000000000AA"]
    let first = DeviceContext.resolve(own: own, confirmed: [[thisUDID, other]])
    check(first.udid == nil && first.ownDevices?.count == 2 && first.includes(profile) == true, "install narrows to two")
    let second = DeviceContext.resolve(own: own, confirmed: [[thisUDID, other], [thisUDID.lowercased(), "X"]])
    check(second.udid == thisUDID.uppercased(), "installs pin the UDID", "\(second)")
    check(DeviceContext.resolve(own: own, confirmed: [["Z"]]).ownDevices?.count == 3, "contradicting record ignored")
    check(DeviceContext.resolve(own: nil, confirmed: [[thisUDID]]).udid == thisUDID, "no own profile, one install")
    check(DeviceContext.resolve(own: nil, confirmed: []) == .unknown, "nothing known")
} catch { check(false, "device context", "\(error)") }

// MARK: Passwords

let notes = CertificateIntake.passwordsFromNotes(["Thanks!\nPassword: s3ller\n", "mật khẩu = \"abc 1\"", "pass:\tq1"])
check(notes.contains("s3ller") && notes.contains("abc 1") && notes.contains("abc") && notes.contains("q1"),
      "note passwords", "\(notes)")
check(CertificateIntake.passwordHints(fromPath: "Pass 7788/cert.p12") == ["7788"], "folder hint",
      "\(CertificateIntake.passwordHints(fromPath: "Pass 7788/cert.p12"))")
check(CertificateIntake.passwordHints(fromPath: "certs/pw-abc.txt") == ["abc"], "file hint")
check(CertificateIntake.passwordHints(fromPath: "dist/cert.p12").isEmpty, "no hint")
check(CertificateIntake.displayName("iPhone Distribution: Jane Appleseed (A1B2C3D4E5)") == "Jane Appleseed", "display name")

// MARK: Links

let feather = URL(string: "feather://import-certificate?p12=\(load("distA_1.p12").base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&mobileprovision=\(load("adhocA.mobileprovision").base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&password=MQ==")!
if case .inline(let p12, let prof, let pw) = CertificateLink.parse(feather) {
    check(p12 == load("distA_1.p12") && prof == load("adhocA.mobileprovision") && pw == "1", "feather link")
} else { check(false, "feather link") }

let fsLink = URL(string: feather.absoluteString.replacingOccurrences(of: "feather://", with: "fastsign://"))!
if case .inline(let p12, let prof, let pw) = CertificateLink.parse(fsLink) {
    check(p12 == load("distA_1.p12") && prof == load("adhocA.mobileprovision") && pw == "1", "fastsign import-certificate link")
} else { check(false, "fastsign import-certificate link") }
let upper = URL(string: feather.absoluteString.replacingOccurrences(of: "feather://import-certificate", with: "FastSign://Import-Certificate"))!
check(CertificateLink.parse(upper) != nil, "scheme and host are case-insensitive")
for s in ["https://evil.example/import-certificate?p12=AA&mobileprovision=AA", "fastsign://source?url=https://x/repo.json",
          "fastsign://import-certificate?p12=AA"] {
    check(CertificateLink.parse(URL(string: s)!) == nil, "not a certificate link: \(s.prefix(40))")
}
check(CertificateLink.parse(URL(string: "https://fastsign.dev/#x=1")!) == nil, "not a link")
let huge = "fastsign://import-certificate?p12=" + String(repeating: "A", count: CertificateLink.maxLinkBytes) + "&mobileprovision=AA"
check(CertificateLink.parse(URL(string: huge)!) == nil, "oversized link refused before decoding")

// MARK: Copy rules (every problem kind has a title, message and fix with no em dash)

for kind in CertificateImportProblem.Kind.allCases {
    let problem = CertificateCopy.problem(kind, file: "x.p12", date: Date(), found: .init())
    let all = problem.title + problem.message + problem.fix
    check(!all.contains("\u{2014}") && !problem.title.isEmpty && !problem.message.isEmpty && !problem.fix.isEmpty, "copy \(kind.rawValue)")
}

// MARK: One real pair (a local test certificate, read-only). Prints facts only.

if let dir = realDir {
    let files = ["cert.p12", "cert.mobileprovision", "password.txt"].compactMap { name -> IntakeFile? in
        (try? Data(contentsOf: dir.appendingPathComponent(name))).map { IntakeFile(path: name, data: $0) }
    }
    let inputs = CertificateIntake.gather(files)
    let analysis = CertificateIntake.analyse(inputs, typed: nil, exportPassword: "export-test")
    check(analysis.profiles.first?.appleSigned == true, "real: profile signed by Apple (built-in roots)")
    check(analysis.opened.count == 1, "real: p12 opens with the password file")
    check(analysis.pairs.count == 1, "real: p12 and profile pair")
    let decision = CertificateIntake.decide(analysis, .init(device: .unknown))
    switch decision {
    case .ready(let pair, let found, let notes, _):
        print("real: ready, kind=\(pair.profile.profile.kind(leafCommonName: pair.identity.info.commonName)), password from \(found.password?.rawValue ?? "-"), notes=\(notes.map(\.kind.rawValue))")
    case .problem(let problem): print("real: problem \(problem.kind.rawValue)")
    case .choose: print("real: choose")
    }
}

// MARK: OCSP answers are believed only when the issuer signed them and they're current; nothing crashes.
do {
    let leaf = load("distA.cer"), wwdr = load("wwdr.cer")
    func parse(_ name: String) -> Int? { ZS.ocspParse(load(name), leaf: leaf, issuer: wwdr)?.status }
    check(parse("ocsp_good.der") == 0, "OCSP: issuer-signed good is good")
    let rev = ZS.ocspParse(load("ocsp_revoked.der"), leaf: leaf, issuer: wwdr)
    check(rev?.status == 1 && rev?.revokedAt == Date(timeIntervalSince1970: 1_780_056_000), "OCSP: issuer-signed revoked, with its date",
          "\(String(describing: rev))")
    check(parse("ocsp_unknown.der") == 2, "OCSP: responder's own unknown stays unknown")
    check(parse("ocsp_delegated.der") == 0, "OCSP: good from a responder certificate the issuer made for OCSP")
    check(parse("ocsp_delegated_revoked.der") == 1, "OCSP: revoked from the delegated responder")
    for (name, what) in [("ocsp_noeku.der", "signed by an issuer certificate not meant for OCSP"),
                         ("ocsp_forged_good.der", "forged good (same name as the issuer, other key)"),
                         ("ocsp_forged_revoked.der", "forged revoked"),
                         ("ocsp_stale.der", "old good replayed after its nextUpdate"),
                         ("ocsp_future.der", "good dated in the future"),
                         ("ocsp_other_cert.der", "answer about another certificate"),
                         ("ocsp_unauthorized.der", "unsuccessful response")] {
        check(parse(name) == nil, "OCSP: \(what) is unknown", "\(String(describing: parse(name)))")
    }
    check(parse("ocsp_no_next.der") == 0, "OCSP: no nextUpdate is still current")
    check(ZS.ocspParse(load("ocsp_good.der"), leaf: leaf, issuer: load("distB.cer")) == nil, "OCSP: wrong issuer given is unknown")

    // Break a good and a revoked answer in random ways. Good must never turn into revoked, or the other way around.
    var seed: UInt64 = 0x5EED_0C5F
    func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(truncatingIfNeeded: seed >> 33) }
    var flipped = 0, survived = 0, total = 0
    for (base, from) in [("ocsp_good.der", 0), ("ocsp_delegated_revoked.der", 1)] {
        let src = [UInt8](load(base))
        for n in 0..<2500 {
            var bytes = src
            switch n % 4 {
            case 0: for _ in 0...(next() % 3) { let i = next() % bytes.count; bytes[i] ^= UInt8(1 << (next() % 8)) }
            case 1: bytes[next() % bytes.count] = UInt8(next() % 256)
            case 2: bytes = Array(bytes.prefix(next() % bytes.count))
            default: bytes.insert(UInt8(next() % 256), at: next() % bytes.count)
            }
            total += 1
            let status = ZS.ocspParse(Data(bytes), leaf: leaf, issuer: wwdr)?.status
            if let status, status != from, status != 2 { flipped += 1 }
            if status != nil { survived += 1 }
        }
        for len in 0..<src.count { _ = ZS.ocspParse(Data(src.prefix(len)), leaf: leaf, issuer: wwdr); total += 1 }
    }
    for n in 0..<500 { _ = ZS.ocspParse(Data((0..<(n * 7 % 3000)).map { _ in UInt8(next() % 256) }), leaf: leaf, issuer: wwdr); total += 1 }
    check(flipped == 0, "OCSP: \(total) mutated or random answers, none flips good and revoked", "\(flipped) flipped")
    print("ocsp fuzz: \(total) inputs, \(survived) still verified (unsigned parts touched), \(flipped) flipped")

    // At most one automatic check an hour per certificate, answered or not.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    check(RevocationCheck.due(checkedAt: nil, triedAt: nil, now: now), "revocation timing: never checked: due")
    check(!RevocationCheck.due(checkedAt: now.addingTimeInterval(-600), triedAt: nil, now: now), "revocation timing: answered 10 minutes ago: not due")
    check(!RevocationCheck.due(checkedAt: now.addingTimeInterval(-7200), triedAt: now.addingTimeInterval(-60), now: now),
          "revocation timing: no answer a minute ago (offline): not due, even with an old answer")
    check(RevocationCheck.due(checkedAt: now.addingTimeInterval(-7200), triedAt: now.addingTimeInterval(-3600), now: now), "revocation timing: both an hour old: due")
}
// MARK: Several profiles for one certificate

do {
    let context = CertificateIntake.Context(now: Date(), device: here, revocation: [:])
    func certificate(_ profile: String, p12: String = "distA_1.p12") -> Certificate {
        CertificateIntake.certificate(intake([p12, profile]).analysis.pairs[0], ctx: context)
    }
    var wildcard = certificate("adhocA.mobileprovision")
    var car = certificate("carA.mobileprovision")
    check(CertificateIntake.stored(car, in: [wildcard]) == nil, "another App ID for the same certificate: kept beside")
    car.id += ".1"
    check(car.leafID == wildcard.id && wildcard.leafID == wildcard.id, "leafID is the certificate's, whichever profile")
    let both = [wildcard, car]
    check(CertificateIntake.stored(certificate("adhocA.mobileprovision"), in: both)?.id == wildcard.id, "same profile again: found")
    check(CertificateIntake.stored(certificate("carA_renewed.mobileprovision"), in: both)?.id == car.id, "renewed: replaces its own, not the first")
    check(CertificateIntake.stored(certificate("adhocA_edited.mobileprovision"), in: both)?.id == wildcard.id, "edited, same name: replaces")
    check(CertificateIntake.stored(certificate("adhocA_longer.mobileprovision"), in: both)?.id == wildcard.id, "renewed under another name, same permissions: replaces")
    check(CertificateIntake.stored(certificate("carA_wildcard.mobileprovision"), in: both) == nil, "same App ID, other name and permissions: kept beside")
    check(CertificateIntake.stored(certificate("entA.mobileprovision"), in: both) == nil, "other type: kept beside")
    check(CertificateIntake.stored(certificate("adhocB.mobileprovision", p12: "distB_1.p12"), in: both) == nil, "another certificate of the team: kept beside")
    wildcard.profileName = nil
    wildcard.profileUUID = nil
    check(CertificateIntake.stored(certificate("adhocA.mobileprovision"), in: [wildcard])?.id == wildcard.id, "saved without a profile name: still found")

    let run = intake(["distA_1.p12", "adhocA.mobileprovision", "adhocA_longer.mobileprovision", "carA.mobileprovision"])
    if case .ready(let pair, _, _, _) = run.decision {
        let extras = CertificateIntake.extras(run.analysis, context, besides: pair)
        check(extras.map(\.profile.profile.name) == ["Car"], "one p12, three profiles: the other App ID is an extra, the older copy isn't",
              "\(extras.map(\.profile.profile.name))")
    } else { check(false, "one p12, three profiles: ready", describe(run.decision)) }
}

// MARK: One ZIP, three certificates (a development one and two distribution ones), one password note

/// What a whole import ends with, the way LiveEngine runs it: the pick (the recommended one when several are as good),
/// every extra, and what the notes say about the rest.
struct Whole {
    var run: Run
    var added: [CertificateIntake.Pair]
    var leftOut: [CertificateIntake.LeftOut]
    var notes: [CertificateImportNote]
    var leaves: Set<String> { Set(added.map { $0.identity.info.commonName }) }
    var said: String { notes.map(\.text).joined(separator: " ") }
}

func importWhole(_ name: String, typed: String? = nil, revocation: [String: CertificateIntake.Revocation] = [:],
                 skipLocked: Bool = false, known: [String] = []) -> Whole {
    var run = intake([name], typed: typed, revocation: revocation, skipLocked: skipLocked, known: known)
    if case .choose(let candidates, _) = run.decision, let pick = candidates.first(where: \.recommended) {
        run = intake([name], typed: typed, revocation: revocation, choice: pick.id, skipLocked: skipLocked, known: known)
    }
    guard case .ready(let pair, _, let notes, _) = run.decision else { return Whole(run: run, added: [], leftOut: [], notes: []) }
    let context = CertificateIntake.Context(now: Date(), device: here, revocation: revocation)
    let added = [pair] + CertificateIntake.extras(run.analysis, context, besides: pair)
    let leftOut = CertificateIntake.leftOut(run.analysis, context, saved: Set(added.map(\.identity.info.sha256)))
    return Whole(run: run, added: added, leftOut: leftOut,
                 notes: CertificateIntake.importNotes(notes, alsoAdded: added.count - 1, leftOut: leftOut))
}

let trioDevCN = "Apple Development: Trio Test (TEAMID0007)"
let trioDistCN = "iPhone Distribution: Trio Test (TEAMID0007)"
let trioDist2CN = "Apple Distribution: Trio Test (TEAMID0007)"
let trioAll: Set<String> = [trioDevCN, trioDistCN, trioDist2CN]
let trioDevFile = "development_0f1e2d3c-a01/trio_dev.p12"

// Every way people write the password note. Before, a password with a space in it was only found after a ":" or "=",
// so in most of these only the distribution certificate opened and the other two were dropped without a word.
for layout in ["names", "labels", "equals", "dash", "space", "nextline", "bare", "crlf", "utf16", "utf16be", "utf8bom",
               "shared", "shared_bare"] {
    let whole = importWhole("trio_\(layout).zip")
    check(whole.leaves == trioAll && whole.leftOut.isEmpty, "trio \(layout): all three added, nothing left out",
          "\(whole.leaves.sorted()) left out \(whole.leftOut) \(describe(whole.run.decision))")
    check(whole.said.contains("Also added 2 more certificates") && !whole.said.contains("Didn't add"),
          "trio \(layout): says the other two were added", whole.said)
}

// Mixes of certificates, all with the same note.
do {
    // The second distribution folder holds the same certificate with a profile for one app: both profiles kept.
    let sameCert = importWhole("trio_same_cert.zip")
    check(sameCert.leaves == [trioDevCN, trioDistCN] && sameCert.added.count == 3 && sameCert.leftOut.isEmpty,
          "trio, same certificate twice, other App ID: kept beside, nothing left out",
          "\(sameCert.added.map(\.profile.profile.name)) \(sameCert.leftOut)")
    // Same certificate, a profile that's the same in all but name: one copy, and the certificate isn't missing.
    let sameProfile = importWhole("trio_same_profile.zip")
    check(sameProfile.leaves == [trioDevCN, trioDistCN] && sameProfile.added.count == 2 && sameProfile.leftOut.isEmpty,
          "trio, same certificate twice, same profile: one copy, nothing left out",
          "\(sameProfile.added.map(\.profile.profile.name)) \(sameProfile.leftOut)")

    // A development certificate is never dropped for being one. When it can't be used, the note says which and why.
    let away = importWhole("trio_dev_away.zip")
    check(away.leaves == [trioDistCN, trioDist2CN] && away.leftOut == [.init(file: trioDevFile, reason: .deviceNotIncluded)],
          "trio, dev profile without this device: left out and named", "\(away.leaves) \(away.leftOut)")
    check(away.said.contains("Didn't add \(trioDevFile): it isn't for this \(Device.name).")
          && away.said.contains("Also added 1 more certificate"), "trio, dev without this device: note", away.said)

    let devSHA = ZS.certInfo(load("trioDev.cer"))!.sha256
    let revoked = importWhole("trio_names.zip", revocation: [devSHA: .init(revoked: true, revokedAt: revokedAt)])
    check(revoked.leaves == [trioDistCN, trioDist2CN] && revoked.leftOut == [.init(file: trioDevFile, reason: .revoked)]
          && revoked.said.contains("Didn't add \(trioDevFile): Apple revoked it."), "trio, dev revoked: left out and named",
          "\(revoked.leaves) \(revoked.said)")

    let expired = importWhole("trio_dev_expired.zip")
    check(expired.leaves == [trioDistCN, trioDist2CN] && expired.leftOut.map(\.reason) == [.certificateExpired]
          && expired.said.contains("it has expired"), "trio, dev expired: left out and named", "\(expired.leaves) \(expired.said)")

    // A dev .p12 the note doesn't open, next to two distribution pairs that do. Before, it was dropped without asking.
    let otherDevFile = "development_0f1e2d3c-a01/trio_dev_other.p12"
    let locked = intake(["trio_dev_locked.zip"])
    expectProblem("trio, dev locked: asks for its password", locked, .needsPassword, canSkip: true,
                  contains: "\(otherDevFile) is locked, so FastSign can't add it yet.", hasCandidate: true)
    let skipped = importWhole("trio_dev_locked.zip", skipLocked: true)
    check(skipped.leaves == [trioDistCN, trioDist2CN]
          && skipped.said.contains("Didn't add \(otherDevFile): it's locked."),
          "trio, dev locked, skipped: named", "\(skipped.leaves) \(skipped.said)")
    let unlocked = importWhole("trio_dev_locked.zip", typed: "not in the note")
    check(unlocked.leaves == trioAll && unlocked.leftOut.isEmpty, "trio, dev locked, password typed: all three",
          "\(unlocked.leaves) \(describe(unlocked.run.decision))")

    // Two locked. The first typed password opens one, so the next ask isn't "wrong password", and it's remembered.
    let first = intake(["trio_two_locked.zip"])
    expectProblem("trio, two locked: asks", first, .needsPassword, canSkip: true)
    let devPW = "Dv:7 q=2", dist2PW = "k9 z!m"
    expectProblem("trio, two locked, one typed: asks for the other, not wrong", intake(["trio_two_locked.zip"], typed: dist2PW),
                  .needsPassword, canSkip: true, contains: "development_0f1e2d3c-a01")
    expectProblem("trio, two locked, a wrong one typed: wrong password",
                  intake(["trio_two_locked.zip"], typed: "nope", known: [dist2PW]), .wrongPassword)
    let both = importWhole("trio_two_locked.zip", typed: devPW, known: [dist2PW])
    check(both.leaves == trioAll && both.leftOut.isEmpty, "trio, two locked, both typed: all three",
          "\(both.leaves) \(describe(both.run.decision))")

    // The note alone, when several are left out.
    let many: [CertificateIntake.LeftOut] = [.init(file: "a/1.p12", reason: .revoked), .init(file: "b/2.p12", reason: .needsPassword),
                                             .init(file: "c/3.p12", reason: .certificateExpired), .init(file: "d/4.p12", reason: .mismatch)]
    check(CertificateIntake.leftOutNote(Array(many.prefix(2)))?.text == "Didn't add a/1.p12 (Apple revoked it) or b/2.p12 (it's locked).",
          "left out note, two", CertificateIntake.leftOutNote(Array(many.prefix(2)))?.text ?? "-")
    check(CertificateIntake.leftOutNote(many)?.text
          == "Didn't add a/1.p12 (Apple revoked it), b/2.p12 (it's locked), c/3.p12 (it has expired) or 1 more.",
          "left out note, four", CertificateIntake.leftOutNote(many)?.text ?? "-")
    check(CertificateIntake.leftOutNote([]) == nil, "left out note, none")
    for kind in CertificateImportProblem.Kind.allCases {
        let text = CertificateIntake.leftOutNote([.init(file: "x.p12", reason: kind)])?.text ?? ""
        check(!text.contains("\u{2014}") && text.hasSuffix("."), "left out note copy \(kind.rawValue)", text)
    }
    let base = [CertificateImportNote(kind: .revocationNotChecked, text: "r"), CertificateImportNote(kind: .otherPairs, text: "o")]
    check(CertificateIntake.importNotes(base, alsoAdded: 0, leftOut: []).map(\.kind) == [.revocationNotChecked, .otherPairs],
          "import notes: nothing else, unchanged")
    check(CertificateIntake.importNotes(base, alsoAdded: 2, leftOut: [many[0]]).map(\.kind) == [.alsoAdded, .leftOut, .revocationNotChecked]
          && CertificateIntake.importNotes(base, alsoAdded: 2, leftOut: [many[0]])[1].text.hasPrefix("Didn't add"),
          "import notes: also added, then left out, vague one gone")
}

// However much there is to try, the common passwords still get their turn.
do {
    let run = intake(["p12_only.zip"], links: (0..<60).map { "wrong\($0)" })
    check(run.analysis.opened.first?.source == .common, "a common password works after sixty wrong ones", describe(run.decision))
}

// A chatty note stays short.
let chatty = (1...12).map { "Line \($0) of a long thank you note with words: and more words" }.joined(separator: "\n")
check(CertificateIntake.passwordsFromNotes([chatty]).count <= CertificateIntake.maxNotePasswords, "note passwords are capped")
check(CertificateIntake.passwordsFromNotes(["dev - pass word"]).contains("pass word"), "note password after a dash, with a space")
check(CertificateIntake.noteText(Data("a: b".utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })) == "a: b", "UTF-16 without a BOM")
check(CertificateIntake.noteText(Data([0xEF, 0xBB, 0xBF]) + Data("x".utf8)) == "x", "UTF-8 BOM dropped")

if let i = args.firstIndex(of: "--ocsp") {
    let dir = URL(fileURLWithPath: args[i + 1])
    func file(_ name: String) -> Data { (try? Data(contentsOf: dir.appendingPathComponent(name))) ?? Data() }
    let status = ZS.ocspParse(file("resp.der"), leaf: file("leaf.der"), issuer: file("issuer.der"))?.status
    check(status == 0 || status == 1, "OCSP: Apple's real answer verifies", "\(String(describing: status))")
    print("real ocsp: status \(status.map(String.init) ?? "unknown")")
}


print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
