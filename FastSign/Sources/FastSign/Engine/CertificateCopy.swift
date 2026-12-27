import Foundation

/// What the import sheet says about each problem: a cause and one thing to do.
enum CertificateCopy {
    struct Detail: Sendable {
        var renewed = false
        var deviceCount = 0
        var platforms: [String] = []
        /// A locked .p12 that would be added beside the one that opened, rather than instead of it.
        var oneMore = false
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func problem(_ kind: CertificateImportProblem.Kind, file: String?, date when: Date?, found: CertificateImportFound,
                        canSkip: Bool = false, detail: Detail = .init()) -> CertificateImportProblem {
        let name = file ?? "This file"
        let on = when.map { " on \(date($0))" } ?? ""
        let (title, message, fix): (String, String, String) = switch kind {
        case .needsProfile:
            ("Add the profile", "Got \(name). Now add the .mobileprovision that came with it.", "Choose the .mobileprovision file.")
        case .needsP12:
            ("Add the certificate", "Got \(name). Now add the .p12 that goes with it.", "Choose the .p12 file.")
        case .needsPassword:
            ("Enter the password",
             !canSkip ? "\(name) is locked and no password in the files opened it."
                 : detail.oneMore ? "\(name) is locked, so FastSign can't add it yet."
                 : "\(name) is locked. It may be a better certificate than the one that opened.",
             "Type the .p12 password.")
        case .wrongPassword:
            ("Wrong password", "That password doesn't open \(name).", "Check it and try again. Passwords are case-sensitive.")
        case .mismatch:
            ("Certificate and profile don't match",
             detail.renewed ? "The profile was made for an older or newer copy of this certificate."
                            : "The profile was made for a different certificate.",
             "Use the profile that came with this certificate.")
        case .deviceNotIncluded:
            ("This certificate isn't for this \(Device.name)",
             "It was made for other devices, so apps signed with it won't install here.",
             "Use a certificate made for this \(Device.name).")
        case .revoked:
            ("Certificate revoked", "Apple revoked this certificate\(on). Apps signed with it won't open.",
             "You'll need a new certificate.")
        case .certificateExpired:
            ("Certificate expired", "This certificate expired\(on).", "You'll need a new certificate.")
        case .profileExpired:
            ("Profile expired", "The profile expired\(on). The certificate itself is still valid.",
             "You'll need a new profile for it.")
        case .notYetValid:
            ("Not valid yet", "This certificate only starts working\(on).",
             "Check the date and time on this \(Device.name), or wait until then.")
        case .appStoreProfile:
            ("App Store profile", "This profile is for uploading to the App Store, so it can't install apps on an \(Device.name).",
             "Use the development or ad hoc profile instead.")
        case .wrongPlatform:
            ("Not an \(Device.name) profile",
             "This profile is for \(detail.platforms.isEmpty ? "another platform" : detail.platforms.joined(separator: ", ")), not iOS.",
             "Use the iOS profile that came with the certificate.")
        case .notACertificate:
            ("No certificate found", "There's no .p12 or .mobileprovision in \(name).",
             "Choose the .zip, or the .p12 and .mobileprovision.")
        case .certificateWithoutKey:
            ("Private key missing", "\(name) has the certificate but not its private key, so it can't sign.",
             "Use the .p12 file instead. A .cer can't sign.")
        case .damagedP12:
            ("Certificate damaged", "\(name) isn't a working .p12.", "Download it again.")
        case .unsupportedP12:
            ("Can't open this .p12", "\(name) uses an encryption FastSign can't read.",
             "Export it again as a .p12.")
        case .damagedProfile:
            ("Profile damaged", "\(name) can't be read.", "Download the .mobileprovision again.")
        case .profileNotFromApple:
            ("Profile not from Apple", "\(name) isn't signed by Apple, so iOS won't accept it.",
             "Use the original .mobileprovision file.")
        case .encryptedZip:
            ("ZIP has a password", "\(name) is locked with its own password.", "Unzip it in Files first, then add what's inside.")
        case .damagedZip:
            ("Can't open the ZIP", "\(name) is damaged or incomplete.", "Download it again.")
        case .tooLarge:
            ("File too large", "\(name) is too big to be a certificate.", "Choose the certificate .zip, or the .p12 and .mobileprovision.")
        case .unreadableFile:
            ("Can't read the file", "\(name) couldn't be read.", "Choose it again.")
        case .linkExpired:
            ("Link expired", "This certificate link has expired. Links last 24 hours.", "Ask for a new link, or add the files instead.")
        case .linkInvalid:
            ("Link not recognised", "This link doesn't contain a certificate.", "Ask for a new link, or add the files instead.")
        case .linkUnreachable:
            ("Couldn't open the link", "FastSign couldn't download the certificate.", "Check your connection and try again.")
        case .couldNotSave:
            ("Couldn't save", "The certificate couldn't be saved on this \(Device.name).", "Try again. If it keeps failing, restart FastSign.")
        }
        return CertificateImportProblem(kind: kind, title: title, message: message, fix: fix, file: file, date: when,
                                        found: found, canSkip: canSkip)
    }
}
