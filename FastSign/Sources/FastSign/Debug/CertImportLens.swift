#if DEBUG
import Foundation

/// `-FSLens cert-<state>` shows Add Certificate with made-up certificates. Nothing in here reads files or touches the
/// real ones.
///
/// States: empty, checking, checking-folder, checking-link (a pasted link), linkbad (no link in there), choose, p12only,
/// profileonly, password, wrongpw (1234 unlocks it), mismatch, wrongdevice, wrongdevice-noid (we don't know this
/// phone's ID), revoked, expired, appstore, notcert, nokey, zippw, minted (plays the animation,
/// minted-1200 stops it 1200 ms in, minted-noid can't check this phone).
extension AppModel {
    func openCertificateLens(_ name: String) async {
        await openLibraryLens("library-full")
        let old = CertLensData.certificate(CertLensData.development)
        applyLibraryFixture(certificates: [old], active: old, library: library)
        importLens = CertLensData.flow(String(name.dropFirst("cert-".count)))
        try? await Task.sleep(for: .milliseconds(300))
        showCertificateSheet = true
    }
}

@MainActor
enum CertLensData {
    static let team = LensFixture.team

    static let adHoc = CertificateCandidate(
        id: "lens-adhoc", name: "Alex Morgan", commonName: "iPhone Distribution: Alex Morgan (\(team))", teamID: team,
        teamName: "Alex Morgan", kind: .adHoc, expires: days(212), deviceCount: 3, includesThisDevice: true,
        revoked: false, p12File: "alex-morgan/dist.p12", profileFile: "alex-morgan/adhoc.mobileprovision",
        profileName: "Alex Morgan Ad Hoc", recommended: true, blocker: nil)

    static let development = CertificateCandidate(
        id: "lens-dev", name: "Alex Morgan", commonName: "iPhone Developer: Alex Morgan (\(team))", teamID: team,
        teamName: "Alex Morgan", kind: .development, expires: days(41), deviceCount: 3, includesThisDevice: true,
        revoked: false, p12File: "alex-morgan/dev.p12", profileFile: "alex-morgan/dev.mobileprovision",
        profileName: "Alex Morgan Development", recommended: false, blocker: nil)

    static func days(_ count: Int) -> Date { Date.now.addingTimeInterval(Double(count) * 86_400 + 3_600) }

    static func certificate(_ candidate: CertificateCandidate) -> Certificate {
        var cert = candidate.passCertificate
        cert.applicationIdentifier = "\(team).*"
        cert.checkedAt = .now
        return cert
    }

    static let zipFound = CertificateImportFound(p12: "alex-morgan/dist.p12", profile: "alex-morgan/adhoc.mobileprovision",
                                                 password: .file, p12Count: 1, profileCount: 1)

    static func problem(_ kind: CertificateImportProblem.Kind, file: String? = nil, date: Date? = nil,
                        found: CertificateImportFound = zipFound, canSkip: Bool = false,
                        detail: CertificateCopy.Detail = .init()) -> CertificateImportProblem {
        CertificateCopy.problem(kind, file: file, date: date, found: found, canSkip: canSkip, detail: detail)
    }

    static func ready(_ candidate: CertificateCandidate, notes: [CertificateImportNote] = []) -> CertificateImportResult {
        .ready(certificate(candidate), CertificateImportReport(outcome: .added, notes: notes, alternatives: [], found: zipFound))
    }

    static func flow(_ state: String) -> CertImportFlow {
        let flow = CertImportFlow()
        flow.lensUDID = .some("00008150-0000000000000000")
        let zip = ["alex-morgan.zip"]
        let p12Found = CertificateImportFound(p12: "alex-morgan.p12", p12Count: 1)
        let profileFound = CertificateImportFound(profile: "alex-morgan.mobileprovision", profileCount: 1)
        let lockedFound = CertificateImportFound(p12: "alex-morgan/dist.p12", profile: "alex-morgan/adhoc.mobileprovision",
                                                 p12Count: 1, profileCount: 1)

        var opening: CertificateImportResult = ready(adHoc)
        // Opens on a problem, and the scripted engine answers with it again.
        func openOn(_ found: CertificateImportProblem, files: [String]) {
            opening = .problem(found)
            flow.setLens(files: files, phase: .problem(found))
        }
        switch state {
        case "empty":
            flow.setLens(files: [], phase: .empty)
        case "checking":
            flow.setLens(files: zip, phase: .checking)
        case "checking-folder":
            flow.setLens(files: ["alex-morgan/", "password.txt"], phase: .checking)
        case "checking-link":
            flow.setLens(files: [], links: [URL(string: "fastsign://import-certificate?p12=AA&mobileprovision=AA")!], phase: .checking)
        case "linkbad":
            openOn(problem(.linkInvalid, found: .init()), files: [])
        case "choose":
            flow.setLens(files: zip, phase: .choosing([development, adHoc], zipFound))
        case "p12only":
            openOn(problem(.needsProfile, file: "alex-morgan.p12", found: p12Found), files: ["alex-morgan.p12"])
        case "profileonly":
            openOn(problem(.needsP12, file: "alex-morgan.mobileprovision", found: profileFound),
                   files: ["alex-morgan.mobileprovision"])
        case "password":
            flow.setLens(files: zip, phase: .problem(problem(.needsPassword, file: "alex-morgan/dist.p12", found: lockedFound)),
                         asked: true)
        case "password-skip":
            flow.setLens(files: zip, phase: .problem(problem(.needsPassword, file: "alex-morgan/dist.p12", found: lockedFound,
                                                             canSkip: true)), asked: true)
        case "wrongpw":
            flow.setLens(files: zip, phase: .problem(problem(.wrongPassword, file: "alex-morgan/dist.p12", found: lockedFound)),
                         password: "hunter22", asked: true)
        case "mismatch":
            let found = CertificateImportFound(p12: "alex-morgan.p12", profile: "old-profile.mobileprovision",
                                               p12Count: 1, profileCount: 1)
            openOn(problem(.mismatch, file: "old-profile.mobileprovision", found: found),
                   files: ["alex-morgan.p12", "old-profile.mobileprovision"])
        case "wrongdevice", "wrongdevice-noid":
            if state == "wrongdevice-noid" { flow.lensUDID = .some(nil) }
            openOn(problem(.deviceNotIncluded, file: "alex-morgan/adhoc.mobileprovision", detail: .init(deviceCount: 3)),
                   files: zip)
        case "revoked":
            openOn(problem(.revoked, file: "alex-morgan/dist.p12", date: days(-3)), files: zip)
        case "expired":
            openOn(problem(.certificateExpired, file: "alex-morgan/dist.p12", date: days(-12)), files: zip)
        case "appstore":
            openOn(problem(.appStoreProfile, file: "alex-morgan/appstore.mobileprovision"), files: zip)
        case "notcert":
            openOn(problem(.notACertificate, file: "holiday-photos.zip", found: .init()), files: ["holiday-photos.zip"])
        case "nokey":
            openOn(problem(.certificateWithoutKey, file: "alex-morgan.cer", found: .init(p12: "alex-morgan.cer")),
                   files: ["alex-morgan.cer"])
        case "zippw":
            openOn(problem(.encryptedZip, file: "alex-morgan.zip", found: .init()), files: zip)
        case let state where state.hasPrefix("minted"):
            flow.setLens(files: zip, phase: .checking)
            flow.lensAutoRun = true
            flow.lensStop = state.split(separator: "-").last.flatMap { Int($0) }
            if state.contains("noid") {
                flow.lensUDID = .some(nil)
                var unsure = adHoc
                unsure.includesThisDevice = nil
                opening = ready(unsure, notes: [.deviceNotChecked, .init(kind: .passwordFound, text: "Unlocked with the password in the files.")])
            }
        default:
            flow.setLens(files: [], phase: .empty)
        }

        // A fake engine. Picking one, or typing 1234, prints the pass. Anything else brings you back to
        // where you started. cert-checking never answers.
        let answer = opening
        let wait: Duration = state.hasPrefix("checking") ? .seconds(3_600) : .milliseconds(1_400)
        flow.importer = { request in
            try? await Task.sleep(for: wait)
            if request.choice == development.id { return ready(development) }
            if request.choice != nil { return ready(adHoc) }
            if let password = request.password, !password.isEmpty {
                return password == "1234" ? ready(adHoc)
                    : .problem(problem(.wrongPassword, file: "alex-morgan/dist.p12", found: lockedFound))
            }
            return answer
        }
        return flow
    }
}
#endif
