import Foundation

// Which certificate an import ends with, and what the sheet says about it.

extension CertificateIntake {
    struct Revocation: Sendable, Equatable {
        var revoked: Bool?                   // nil = Apple didn't answer
        var revokedAt: Date?
    }

    struct Context: Sendable {
        var now = Date()
        var device = DeviceContext.unknown
        var revocation: [String: Revocation] = [:]   // by leaf SHA-256
    }

    enum Decision: Sendable {
        case ready(Pair, CertificateImportFound, notes: [CertificateImportNote], alternatives: [CertificateCandidate])
        case choose([CertificateCandidate], CertificateImportFound)
        case problem(CertificateImportProblem)
    }

    struct Evaluated: Sendable {
        var pair: Pair
        var blockers: [CertificateImportProblem.Kind]
        var includes: Bool?
        var revocation: Revocation?
        var expires: Date
        var kind: Certificate.Kind
        var rank: Rank
    }

    /// How good a pair is. Goes down the list, and the first difference decides.
    struct Rank: Comparable, Sendable {
        var usable: Bool
        var live: Bool
        var notRevoked: Bool
        /// This device is in the profile (2), might be (1), isn't (0).
        var device: Int
        var forDistribution: Bool
        /// What the file names suggest (nameHint).
        var hint: Int
        var expires: Date

        private var order: [Double] {
            [usable ? 1 : 0, live ? 1 : 0, notRevoked ? 1 : 0, Double(device), forDistribution ? 1 : 0, Double(hint),
             expires.timeIntervalSince1970]
        }
        static func < (lhs: Rank, rhs: Rank) -> Bool { lhs.order.lexicographicallyPrecedes(rhs.order) }
    }

    static func evaluate(_ pair: Pair, _ ctx: Context) -> Evaluated {
        let profile = pair.profile.profile
        let info = pair.identity.info
        let revocation = ctx.revocation[info.sha256]
        let includes = ctx.device.includes(profile)
        let kind = profile.kind(leafCommonName: info.commonName)
        var blockers: [CertificateImportProblem.Kind] = []
        let appStore = !profile.provisionsAllDevices && profile.devices.isEmpty
        if appStore { blockers.append(.appStoreProfile) }
        if !profile.isForIOS { blockers.append(.wrongPlatform) }
        if !pair.profile.appleSigned { blockers.append(.profileNotFromApple) }
        if revocation?.revoked == true { blockers.append(.revoked) }
        if info.notAfter <= ctx.now { blockers.append(.certificateExpired) }
        else if profile.expiration <= ctx.now { blockers.append(.profileExpired) }
        if info.notBefore > ctx.now.addingTimeInterval(300) { blockers.append(.notYetValid) }
        if includes == false && !appStore { blockers.append(.deviceNotIncluded) }

        let expires = min(profile.expiration, info.notAfter)
        let rank = Rank(usable: !appStore && profile.isForIOS && pair.profile.appleSigned,
                        live: !blockers.contains { [.certificateExpired, .profileExpired, .notYetValid].contains($0) },
                        notRevoked: revocation?.revoked != true,
                        device: includes == true ? 2 : includes == nil ? 1 : 0,
                        forDistribution: !profile.getTaskAllow || profile.provisionsAllDevices,
                        hint: nameHint(pair.profile.file.path) + nameHint(pair.identity.file.path),
                        expires: expires)
        return Evaluated(pair: pair, blockers: blockers, includes: includes, revocation: revocation, expires: expires,
                         kind: kind, rank: rank)
    }

    static func better(_ lhs: Evaluated, _ rhs: Evaluated) -> Bool {
        lhs.rank == rhs.rank ? lhs.pair.id < rhs.pair.id : lhs.rank > rhs.rank
    }

    static func decide(_ analysis: Analysis, _ ctx: Context, choice: String? = nil, skipLocked: Bool = false) -> Decision {
        var chooser = Chooser(analysis, ctx)
        return chooser.decide(choice: choice, skipLocked: skipLocked)
    }

    /// One pass over what the files hold. `found` is what the answer says about them.
    private struct Chooser {
        let analysis: Analysis
        let ctx: Context
        /// Every pair, best first.
        let all: [Evaluated]
        var found: CertificateImportFound

        init(_ analysis: Analysis, _ ctx: Context) {
            self.analysis = analysis
            self.ctx = ctx
            all = analysis.pairs.map { evaluate($0, ctx) }.sorted(by: better)
            found = CertificateImportFound(
                p12: (analysis.opened.first?.file ?? analysis.locked.first ?? analysis.inputs.identities.first)?.shortName,
                profile: (analysis.profiles.first?.file ?? analysis.inputs.profiles.first)?.shortName,
                password: analysis.opened.first.map { $0.source },
                p12Count: analysis.inputs.identities.count, profileCount: analysis.inputs.profiles.count)
        }

        mutating func decide(choice: String?, skipLocked: Bool) -> Decision {
            if all.isEmpty { return whatIsMissing() }
            if let choice, let picked = all.first(where: { $0.pair.id == choice }) {
                return picked.blockers.isEmpty ? ready(picked) : blocked(picked)
            }
            let viable = all.filter(\.blockers.isEmpty)
            if !skipLocked, let ask = askAboutLocked(best: viable.first) { return ask }
            guard let best = viable.first else { return blocked(all[0]) }
            if let equals = equallyGood(viable) {
                found.password = best.pair.identity.source
                return .choose(equals.map { candidate($0, recommended: $0.pair.id == best.pair.id) }, found)
            }
            return ready(best)
        }

        /// Nothing paired: says exactly what's missing or wrong.
        private mutating func whatIsMissing() -> Decision {
            let inputs = analysis.inputs
            if inputs.identities.isEmpty {
                if let kind = [.encryptedZip, .damagedZip, .tooLarge, .unreadableFile].first(where: { inputs.problems[$0] != nil }) {
                    return problem(kind, file: inputs.problems[kind])
                }
                if let cer = inputs.bareCertificates.first { return problem(.certificateWithoutKey, file: cer.shortName) }
                if inputs.profiles.isEmpty { return problem(.notACertificate, file: inputs.seen.first) }
                if analysis.profiles.isEmpty, let (file, kind) = analysis.badProfiles.first { return problem(kind, file: file.shortName) }
                return problem(.needsP12, file: found.profile)
            }
            if analysis.opened.isEmpty && analysis.locked.isEmpty { return unusable() }
            if inputs.profiles.isEmpty { return problem(.needsProfile, file: found.p12) }
            if analysis.opened.isEmpty { return askPassword(canSkip: false) }
            if analysis.profiles.isEmpty, let (file, kind) = analysis.badProfiles.first {
                found.profile = file.shortName
                return problem(kind, file: file.shortName)
            }
            if !analysis.locked.isEmpty { return askPassword(canSkip: false) }
            return problem(.mismatch, file: found.profile, detail: .init(renewed: analysis.sameKeyOnly))
        }

        /// None of the .p12s is one, worst news first.
        private mutating func unusable() -> Decision {
            for worst in [CertificateImportProblem.Kind.unsupportedP12, .damagedP12, .certificateWithoutKey, .notACertificate] {
                guard let (file, _) = analysis.unusable.first(where: { $0.1 == worst }) else { continue }
                found.p12 = file.shortName
                let namedP12 = worst == .notACertificate && ["p12", "pfx"].contains(file.ext)
                return problem(namedP12 ? .damagedP12 : worst, file: file.shortName)
            }
            return problem(.notACertificate, file: analysis.inputs.seen.first)
        }

        /// A locked .p12 is worth asking about when a profile in the files has no certificate yet: nothing else works,
        /// or it could be a better one, or one more to add, since every usable certificate in the files gets added.
        /// nil if we don't have to ask.
        private mutating func askAboutLocked(best: Evaluated?) -> Decision? {
            guard !analysis.locked.isEmpty else { return nil }
            let paired = Set(analysis.pairs.map(\.profile.profile.uuid))
            let unmatched = analysis.profiles.map(\.profile).filter {
                !paired.contains($0.uuid) && $0.isForIOS && ($0.provisionsAllDevices || !$0.devices.isEmpty)
            }
            guard let best else { return unmatched.isEmpty ? nil : askPassword(canSkip: false) }
            // A profile that can't work here anyway isn't worth a password.
            let usable = unmatched.filter { $0.expiration > ctx.now && ctx.device.includes($0) != false }
            guard !usable.isEmpty else { return nil }
            let better = !best.rank.forDistribution && usable.contains { !$0.getTaskAllow || $0.provisionsAllDevices }
            return askPassword(canSkip: true, fallback: candidate(best, recommended: true), oneMore: !better)
        }

        /// The usable certificates, once each, when another is as right for this device as the best.
        private func equallyGood(_ viable: [Evaluated]) -> [Evaluated]? {
            var seen = Set<String>()
            let distinct = viable.filter { seen.insert($0.pair.identity.info.sha256).inserted }
            guard distinct.count > 1, distinct[0].rank.device == distinct[1].rank.device,
                  distinct[0].rank.forDistribution == distinct[1].rank.forDistribution else { return nil }
            return distinct
        }

        // MARK: Answers

        private func problem(_ kind: CertificateImportProblem.Kind, file: String? = nil, date: Date? = nil, canSkip: Bool = false,
                             detail: CertificateCopy.Detail = .init(), candidate: CertificateCandidate? = nil) -> Decision {
            var result = CertificateCopy.problem(kind, file: file, date: date, found: found, canSkip: canSkip, detail: detail)
            result.candidate = candidate
            return .problem(result)
        }

        private mutating func askPassword(canSkip: Bool, fallback: CertificateCandidate? = nil, oneMore: Bool = false) -> Decision {
            found.password = nil
            found.p12 = analysis.locked.first?.shortName ?? found.p12
            // A typed password that opened another .p12 wasn't wrong. There's just one more to unlock.
            let refused = analysis.typed.map { typed in !analysis.opened.contains { $0.password == typed } } ?? false
            return problem(refused ? .wrongPassword : .needsPassword, file: found.p12, canSkip: canSkip,
                           detail: .init(oneMore: oneMore), candidate: fallback)
        }

        private mutating func settle(on chosen: Evaluated) {
            found.p12 = chosen.pair.identity.file.shortName
            found.profile = chosen.pair.profile.file.shortName
            found.password = chosen.pair.identity.source
        }

        private mutating func ready(_ chosen: Evaluated) -> Decision {
            settle(on: chosen)
            let others = all.filter { $0.pair.id != chosen.pair.id }
            return .ready(chosen.pair, found, notes: notes(chosen, ctx, others: others.count),
                          alternatives: others.map { candidate($0, recommended: false) })
        }

        private mutating func blocked(_ chosen: Evaluated) -> Decision {
            settle(on: chosen)
            let blocker = chosen.blockers[0]
            let profile = chosen.pair.profile.profile
            let date: Date? = switch blocker {
            case .revoked: chosen.revocation?.revokedAt
            case .certificateExpired: chosen.pair.identity.info.notAfter
            case .profileExpired: profile.expiration
            case .notYetValid: chosen.pair.identity.info.notBefore
            default: nil
            }
            let aboutProfile = [.profileExpired, .appStoreProfile, .wrongPlatform, .profileNotFromApple, .deviceNotIncluded].contains(blocker)
            return problem(blocker, file: aboutProfile ? found.profile : found.p12, date: date,
                           detail: .init(deviceCount: profile.devices.count, platforms: profile.platforms),
                           candidate: candidate(chosen, recommended: false))
        }
    }

    /// The certificate this one replaces, or nil if you should have both. A renewed profile gets a new UUID, so that
    /// doesn't tell us anything. If the type and App ID are the same, and the name or the permissions too, it's the
    /// same one. When in doubt we keep both, because removing one is easy and getting it back isn't.
    static func stored(_ cert: Certificate, in existing: [Certificate]) -> Certificate? {
        let same = existing.filter { $0.leafID == cert.leafID }
        if let uuid = cert.profileUUID, !uuid.isEmpty, let exact = same.first(where: { $0.profileUUID == uuid }) { return exact }
        let alike = same.filter {
            $0.teamID == cert.teamID && $0.kind == cert.kind && $0.applicationIdentifier == cert.applicationIdentifier
        }
        if let name = cert.profileName, !name.isEmpty, let named = alike.first(where: { $0.profileName == name }) { return named }
        return alike.first {
            Set($0.grantedEntitlements) == Set(cert.grantedEntitlements) && Set($0.appGroups) == Set(cert.appGroups)
        }
    }

    /// All the other good ones in the same files, best first, so a zip with five certificates adds five. No broken
    /// ones, no older copies.
    static func extras(_ analysis: Analysis, _ ctx: Context, besides chosen: Pair) -> [Pair] {
        var kept = [certificate(chosen, ctx: ctx)]
        return analysis.pairs.map { evaluate($0, ctx) }.sorted(by: better).filter(\.blockers.isEmpty).map(\.pair)
            .filter { pair in
                let cert = certificate(pair, ctx: ctx)
                guard stored(cert, in: kept) == nil else { return false }
                kept.append(cert)
                return true
            }
    }

    /// What to say about the others we added.
    static func alsoAddedNote(_ count: Int) -> CertificateImportNote {
        .init(kind: .alsoAdded, text: "Also added \(count) more \(count == 1 ? "certificate" : "certificates") from these files.")
    }

    /// A .p12 from the files that isn't in the Library after the import, and why.
    struct LeftOut: Sendable, Equatable {
        var file: String                     // "dev/cert.p12"
        var reason: CertificateImportProblem.Kind
    }

    /// Every .p12 in the files that didn't make it, so nobody is left wondering where a certificate went. `saved` is
    /// the leaf SHA-256 of each certificate now in the Library, the picked one and the extras.
    static func leftOut(_ analysis: Analysis, _ ctx: Context, saved: Set<String>) -> [LeftOut] {
        var result: [LeftOut] = []
        for identity in analysis.opened where !saved.contains(identity.info.sha256) {
            let best = analysis.pairs.filter { $0.identity.info.sha256 == identity.info.sha256 }
                .map { evaluate($0, ctx) }.sorted(by: better).first
            // Usable but not saved means saving it failed.
            let reason = best.map { $0.blockers.first ?? .couldNotSave } ?? (analysis.profiles.isEmpty ? .needsProfile : .mismatch)
            result.append(LeftOut(file: identity.file.shortName, reason: reason))
        }
        result += analysis.locked.map { LeftOut(file: $0.shortName, reason: .needsPassword) }
        // Not every text file we tried, only what somebody would call a certificate.
        result += analysis.unusable.filter { ["p12", "pfx"].contains($0.0.ext) }.map { LeftOut(file: $0.0.shortName, reason: $0.1) }
        return result
    }

    /// One line naming what wasn't added and why. nil when everything was.
    static func leftOutNote(_ items: [LeftOut]) -> CertificateImportNote? {
        guard let first = items.first else { return nil }
        let text: String
        if items.count == 1 {
            text = "Didn't add \(first.file): \(why(first.reason))."
        } else {
            let named = items.prefix(3).map { "\($0.file) (\(why($0.reason)))" }
            let rest = items.count > 3 ? ["\(items.count - 3) more"] : []
            let list = named + rest
            text = "Didn't add \(list.dropLast().joined(separator: ", ")) or \(list[list.count - 1])."
        }
        return .init(kind: .leftOut, text: text)
    }

    /// Why one was left out, short enough to go in a list.
    static func why(_ reason: CertificateImportProblem.Kind) -> String {
        switch reason {
        case .revoked: "Apple revoked it"
        case .certificateExpired: "it has expired"
        case .profileExpired: "its profile has expired"
        case .notYetValid: "it isn't valid yet"
        case .deviceNotIncluded: "it isn't for this \(Device.name)"
        case .appStoreProfile: "its profile is for the App Store"
        case .wrongPlatform: "its profile isn't for iOS"
        case .profileNotFromApple: "its profile isn't from Apple"
        case .needsPassword, .wrongPassword: "it's locked"
        case .needsProfile, .mismatch: "no profile in the files is for it"
        case .certificateWithoutKey: "it has no private key"
        case .couldNotSave: "it couldn't be saved"
        default: "it can't be opened"
        }
    }

    /// The notes for a whole import: what else was added, then what wasn't, then the picked one's own notes. The vague
    /// "Also found" goes once either says more.
    static func importNotes(_ notes: [CertificateImportNote], alsoAdded: Int, leftOut: [LeftOut]) -> [CertificateImportNote] {
        var result = notes
        if alsoAdded > 0 || !leftOut.isEmpty { result.removeAll { $0.kind == .otherPairs } }
        if let note = leftOutNote(leftOut) { result.insert(note, at: 0) }
        if alsoAdded > 0 { result.insert(alsoAddedNote(alsoAdded), at: 0) }
        return result
    }

    static func candidate(_ evaluated: Evaluated, recommended: Bool) -> CertificateCandidate {
        let profile = evaluated.pair.profile.profile
        let info = evaluated.pair.identity.info
        return CertificateCandidate(
            id: evaluated.pair.id, name: displayName(info.commonName), commonName: info.commonName, teamID: profile.teamID,
            teamName: profile.teamName.isEmpty ? displayName(info.commonName) : profile.teamName, kind: evaluated.kind, expires: evaluated.expires,
            deviceCount: profile.provisionsAllDevices ? nil : profile.devices.count, includesThisDevice: evaluated.includes,
            revoked: evaluated.revocation?.revoked, p12File: evaluated.pair.identity.file.shortName,
            profileFile: evaluated.pair.profile.file.shortName, profileName: profile.name, recommended: recommended,
            blocker: evaluated.blockers.first)
    }

    /// "iPhone Distribution: Jane Appleseed (A1B2C3D4E5)" -> "Jane Appleseed".
    static func displayName(_ commonName: String) -> String {
        var name = commonName.replacingOccurrences(of: #"^(Apple|iPhone|iOS) (Distribution|Development|Developer)[^:]*:\s*"#,
                                                   with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s*\([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
        return name.isEmpty ? commonName : name
    }

    static func notes(_ evaluated: Evaluated, _ ctx: Context, others: Int) -> [CertificateImportNote] {
        var result: [CertificateImportNote] = []
        let days = Int(evaluated.expires.timeIntervalSince(ctx.now) / 86_400)
        if days < soonDays {
            result.append(.init(kind: .expiresSoon, text: days <= 0 ? "Expires today." : "Expires in \(days) \(days == 1 ? "day" : "days")."))
        }
        if evaluated.revocation?.revoked == nil {
            result.append(.init(kind: .revocationNotChecked, text: "Apple didn't answer the revocation check. FastSign will try again later."))
        }
        if evaluated.includes == nil {
            result.append(.deviceNotChecked)
        }
        switch evaluated.pair.identity.source {
        case .file: result.append(.init(kind: .passwordFound, text: "Unlocked with the password in the files."))
        case .common: if !evaluated.pair.identity.password.isEmpty {
            result.append(.init(kind: .passwordFound, text: "Unlocked with a common password."))
        }
        case .link: result.append(.init(kind: .passwordFound, text: "Unlocked with the password in the link."))
        default: break
        }
        if others > 0 {
            result.append(.init(kind: .otherPairs, text: "Also found \(others) other \(others == 1 ? "pair" : "pairs") in the files."))
        }
        return result
    }

    /// Builds the stored Certificate for a pair.
    static func certificate(_ pair: Pair, ctx: Context) -> Certificate {
        let profile = pair.profile.profile
        let info = pair.identity.info
        let revocation = ctx.revocation[info.sha256]
        return Certificate(
            id: info.sha256, name: info.commonName, teamID: profile.teamID,
            teamName: profile.teamName.isEmpty ? displayName(info.commonName) : profile.teamName,
            kind: profile.kind(leafCommonName: info.commonName), applicationIdentifier: profile.applicationIdentifier,
            expires: min(profile.expiration, info.notAfter), deviceCount: profile.devices.count,
            includesThisDevice: ctx.device.includes(profile), grantedEntitlements: profile.entitlements.keys.sorted(),
            appGroups: profile.appGroups, revoked: revocation?.revoked, checkedAt: revocation?.revoked == nil ? nil : ctx.now,
            profileName: profile.name, profileUUID: profile.uuid)
    }
}

extension CertificateImportNote {
    /// Also used by the sheet, to leave room for it before the checks are done.
    static var deviceNotChecked: Self {
        .init(kind: .deviceNotChecked, text: "FastSign can't tell whether this \(Device.name) is in the profile.")
    }
}
