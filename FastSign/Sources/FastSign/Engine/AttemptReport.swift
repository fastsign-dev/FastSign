import Foundation

/// Turns an install into text you can paste somewhere. Always fits in one Discord message (2,000 characters). Scrubbed
/// once more at the end, just in case.
enum AttemptReport {
    static let limit = 1900

    static func text(_ attempt: InstallAttempt, recent: [InstallAttempt] = [], salt: String, now: Date = Date(),
                     timeZone: TimeZone = .current) -> String {
        let a = attempt
        let ids = [a.old, a.new].flatMap { [$0.teamID, $0.appID, $0.certificateID, $0.profileID] }.compactMap { $0 }
        let scrubber = LogScrubber(salt: salt, ids: ids)
        let clock = Clock(timeZone)
        var head = ["FastSign install report, \(clock.day(a.startedAt)) \(clock.time(a.startedAt))"]
        head.append("RESULT: " + result(a, now: now, clock: clock))
        head.append("FITS: " + fits(a))
        head.append("UPDATE: " + update(a))
        head.append("PHONE: \(a.model), iOS \(a.iOS), FastSign \(a.fastSign)" + (a.freeBytes.map { ", \(size($0)) free" } ?? ""))
        if let tries = tries(a, recent, now: now, clock: clock) { head.append("TRIES: " + tries) }
        head.append("APP: " + [short(a.name, 40), short(a.bundleID, 70), a.signedBytes.map(size) ?? "",
                               short(a.source, 50), a.customised ? "customised" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        if a.replacing { head.append("OLD: " + copy(a.old, scrubber, clock)) }
        head.append("NEW: " + copy(a.new, scrubber, clock))
        head.append("SEES: " + sees(a))
        head.append("TIMES: " + times(a, now: now))

        // The newest steps that fit under the summary.
        func clean(_ line: String) -> String {
            short(scrubber.scrub(line).replacingOccurrences(of: "`", with: "'"), 400)
        }
        var body = head.map(clean).joined(separator: "\n")
        let room = limit - "```\n\n```".utf16.count
        if body.utf16.count > room { body = cut(body, room) }
        var steps: [String] = []
        var used = body.utf16.count + "\nSTEPS:".utf16.count
        for line in a.lines.flatMap({ $0.split(separator: "\n").map(String.init) }).reversed() {
            let line = short(clean(line), 160)
            used += line.utf16.count + 1
            if used > room { break }
            steps.insert(line, at: 0)
        }
        if !steps.isEmpty { body += "\nSTEPS:\n" + steps.joined(separator: "\n") }
        return "```\n" + body + "\n```"
    }

    /// Under the app's name in Settings: "18:04, didn't finish".
    static func when(_ a: InstallAttempt, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let clock = Clock(timeZone)
        let when = clock.day(a.startedAt) == clock.day(now) ? clock.time(a.startedAt) : clock.day(a.startedAt)
        return "\(when), \(word(a.outcome))"
    }

    // MARK: - The first lines

    static func word(_ outcome: InstallAttempt.Outcome) -> String {
        switch outcome {
        case .running: "still going"
        case .installed: "installed"
        case .failed: "failed"
        case .cancelled: "cancelled"
        case .interrupted: "didn't finish"
        case .landedLate: "installed late"
        }
    }

    private static func result(_ a: InstallAttempt, now: Date, clock: Clock) -> String {
        let said = a.message.map { " Screen said: \"\($0)\"" } ?? ""
        switch a.outcome {
        case .running:
            return "Still going after \(seconds(now.timeIntervalSince(a.startedAt))), \(a.stage.label)."
        case .installed: return "Installed."
        case .failed: return "Failed while \(a.stage.label)." + said
        case .cancelled: return "Cancelled while \(a.stage.label)."
        case .interrupted: return "FastSign was closed while \(a.stage.label)."
        case .landedLate:
            return "Installed after FastSign stopped watching" + (a.landedAt.map { ", seen \(clock.time($0))" } ?? "") + "." + said
        }
    }

    /// What it probably was. If nothing fits it says "Unknown", it doesn't make something up.
    static func fits(_ a: InstallAttempt) -> String {
        let proven = " (not proven)"
        switch a.outcome {
        case .installed: return "Nothing wrong seen"
        case .cancelled: return "Cancelled by the user"
        case .landedLate:
            return a.replacing ? "The old copy was still open and iOS waited for it to close" + proven
                : "iOS took longer than FastSign waited" + proven
        case .running, .failed, .interrupted: break
        }
        if a.stage < .openingPrompt { return "Stopped before Apple's prompt, so not iOS refusing it" }
        if a.stage <= .prompt { return "iOS never asked for the app: Install not tapped, or the prompt couldn't hand over" + proven }
        if a.new.revoked == true { return "Certificate revoked" }
        if let expires = a.new.expires, expires < (a.endedAt ?? a.lastAliveAt) { return "Certificate expired" }
        if a.new.deviceIncluded == false { return "This phone isn't in the certificate's profile" }
        if a.replacing, differ(a.old.teamID, a.new.teamID) == true { return "Old copy is from another team, which iOS won't replace" }
        if a.replacing, differ(a.old.appID, a.new.appID) == true { return "Old copy has a different App ID, which iOS won't replace" + proven }
        if let free = a.freeBytes, let bytes = a.signedBytes, Double(free) < Double(bytes) * 1.1 + 200_000_000 { return "Not enough space" + proven }
        if a.stage == .copying, a.lastByteAt == nil { return "iOS kept it waiting, most likely for other installs or updates" + proven }
        if a.stage == .copying { return "iOS stopped fetching the app part way" + proven }
        if a.replacing, a.askedToCloseAt != nil { return "Old copy still open, so iOS is holding the update" + proven }
        if a.stage == .installing, a.progressLast != nil, a.progressGoneAt == nil { return "iOS was still installing it when FastSign stopped" + proven }
        if hiddenCopy(a), a.stage == .installing { return "Maybe an old copy FastSign can't see, like the App Store's" + proven }
        return "Unknown"
    }

    /// No copy seen, on an iOS that hides other apps, so there may still be one.
    private static func hiddenCopy(_ a: InstallAttempt) -> Bool { !a.replacing && a.proxyWorks == false }

    private static func update(_ a: InstallAttempt) -> String {
        guard a.replacing else {
            return a.stage < .openingPrompt && a.old.present == nil ? "not checked yet"
                : hiddenCopy(a) ? "can't tell, this iOS hides other apps" : a.old.present == false ? "no, first install" : "no old copy seen"
        }
        func compare(_ what: String, _ old: String?, _ new: String?) -> String {
            switch differ(old, new) {
            case false?: "same \(what)"
            case true?: "DIFFERENT \(what)"
            case nil: "\(what) not recorded"
            }
        }
        return "\(version(a.old)) > \(version(a.new)), " + [
            compare("team", a.old.teamID, a.new.teamID), compare("App ID", a.old.appID, a.new.appID),
            compare("certificate", a.old.certificateID, a.new.certificateID),
            compare("profile", a.old.profileID, a.new.profileID)].joined(separator: ", ")
    }

    /// Compares the real values. nil when either isn't known.
    private static func differ(_ a: String?, _ b: String?) -> Bool? {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return nil }
        return a != b
    }

    // MARK: - The evidence

    private static func tries(_ a: InstallAttempt, _ recent: [InstallAttempt], now: Date, clock: Clock) -> String? {
        let others = recent.filter {
            $0.id != a.id && $0.bundleID == a.bundleID && !a.bundleID.isEmpty && now.timeIntervalSince($0.startedAt) < 7 * 86400
        }
        guard !others.isEmpty else { return nil }
        return "\(others.count) more in 7 days: " + others.prefix(4)
            .map { "\(clock.day($0.startedAt)) \(clock.time($0.startedAt)) \(word($0.outcome))" }.joined(separator: ", ")
    }

    private static func copy(_ c: InstallAttempt.Copy, _ scrubber: LogScrubber, _ clock: Clock) -> String {
        func id(_ what: String, _ value: String?) -> String { "\(what) " + (value.map(scrubber.tag) ?? "not recorded") }
        var parts = [version(c), id("team", c.teamID), id("App ID", c.appID) + (c.appID?.hasSuffix("*") == true ? " (wildcard)" : ""), id("cert", c.certificateID), id("profile", c.profileID)]
        if let kind = c.kind { parts.append(kind) }
        if let expires = c.expires { parts.append("expires \(clock.date(expires))") }
        if let revoked = c.revoked { parts.append(revoked ? "REVOKED" : "not revoked") }
        if let included = c.deviceIncluded { parts.append(included ? "phone in profile" : "phone NOT in profile") }
        if let at = c.installedAt { parts.append("installed \(clock.day(at)) \(clock.time(at))") }
        return parts.joined(separator: ", ")
    }

    private static func sees(_ a: InstallAttempt) -> String {
        var parts = [a.checkScheme == nil ? "no check scheme" : "check scheme set"]
        if let works = a.proxyWorks { parts.append(works ? "app list works" : "app list unreliable") }
        if a.new.kind == "adHoc" || a.new.kind == "development" {
            parts.append(a.developerModeOn == true ? "Developer Mode on" : "Developer Mode not known")
        }
        if let first = a.progressFirst, let last = a.progressLast {
            parts.append("iOS progress \(percent(first)) to \(percent(last))" + (a.progressGoneAt == nil ? "" : ", then gone"))
        } else if a.stage >= .copying {
            parts.append("no iOS progress")
        }
        parts.append("left FastSign \(a.timesAway)x")
        return parts.joined(separator: ", ")
    }

    private static func times(_ a: InstallAttempt, now: Date) -> String {
        func at(_ what: String, _ date: Date?) -> String? { date.map { "\(what) \(seconds($0.timeIntervalSince(a.startedAt)))" } }
        return [at("prompt", a.linkOpenedAt), at("iOS asked", a.firstRequestAt), at("last byte", a.lastByteAt),
                a.firstRequestAt == nil ? nil : "sent \(a.sentPercent)%", at("asked to close app", a.askedToCloseAt),
                at("seen on phone", a.landedAt),
                at(a.outcome == .running ? "now" : "ended", a.outcome == .running ? now : a.endedAt)]
            .compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: - Words

    private static func version(_ c: InstallAttempt.Copy) -> String {
        switch (c.version, c.build) {
        case (let v?, let b?): short(v, 20) + " (\(short(b, 20)))"
        case (let v?, nil): short(v, 20)
        case (nil, let b?): "build \(short(b, 20))"
        case (nil, nil): "version not recorded"
        }
    }

    private static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
    private static func seconds(_ value: TimeInterval) -> String {
        value < 600 ? "\(Int(value.rounded())) s" : value < 7200 ? "\(Int(value / 60)) min" : "\(Int(value / 3600)) h"
    }
    private static func size(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : mb >= 10 ? "\(Int(mb)) MB" : String(format: "%.1f MB", mb)
    }

    private static func short(_ text: String, _ max: Int) -> String { text.count > max ? String(text.prefix(max - 1)) + "\u{2026}" : text }

    /// Discord counts UTF-16 units, and a cut must never split a character.
    private static func cut(_ text: String, _ units: Int) -> String {
        var out = "", used = 0
        for char in text {
            used += String(char).utf16.count
            if used > units { break }
            out.append(char)
        }
        return out
    }

    /// Fixed English formats, so a report reads the same from any phone.
    private struct Clock {
        private let formatter = DateFormatter()
        init(_ zone: TimeZone) { formatter.locale = Locale(identifier: "en_GB_POSIX"); formatter.timeZone = zone }
        private func string(_ date: Date, _ format: String) -> String { formatter.dateFormat = format; return formatter.string(from: date) }
        func time(_ date: Date) -> String { string(date, "HH:mm") }
        func day(_ date: Date) -> String { string(date, "d MMM") }
        func date(_ date: Date) -> String { string(date, "yyyy-MM-dd") }
    }
}
