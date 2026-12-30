import Foundation

/// Compares versions like people do: 1.5.9 is older than 1.5.14, 1.0 is the same as 1.0.0, and 1.1.0-beta.13 comes
/// before 1.1.0.
enum VersionOrder {
    /// Digit runs with leading zeros dropped: "v2.01-beta3" -> ["2", "1", "3"].
    static func parts(_ version: String) -> [Substring] {
        version.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { part in
            let trimmed = part.drop { $0 == "0" }
            return trimmed.isEmpty ? Substring("0") : trimmed
        }
    }

    /// Words for a version that isn't out yet, earliest first. Not a plain "b": 1.0.0-b24 is often just build 24.
    private static let early = [["nightly", "dev"], ["alpha"], ["beta"], ["preview", "pre"], ["rc"]]

    /// "1.1.0-beta.13" -> "1.1.0-", which one of `early` it is, and ".13". A finished version comes after all of them.
    private static func split(_ version: String) -> (release: Substring, stage: Int, rest: Substring) {
        var start = version.startIndex
        while let from = version[start...].firstIndex(where: \.isLetter) {
            let end = version[from...].firstIndex { !$0.isLetter } ?? version.endIndex
            let word = version[from..<end].lowercased()
            if let stage = early.firstIndex(where: { $0.contains(word) }) { return (version[..<from], stage, version[end...]) }
            start = end
        }
        return (version[...], early.count, "")
    }

    /// -1, 0 or 1.
    static func compare(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let left = split(a), right = split(b)
        let byRelease = numbers(String(left.release), String(right.release))
        if byRelease != 0 { return byRelease }
        if left.stage != right.stage { return left.stage < right.stage ? -1 : 1 }
        return numbers(String(left.rest), String(right.rest))
    }

    /// Anything missing is 0. Compares the digits as text, so even silly numbers work.
    private static func numbers(_ a: String, _ b: String) -> Int {
        let partsA = parts(a), partsB = parts(b)
        for i in 0..<max(partsA.count, partsB.count) {
            let left = i < partsA.count ? partsA[i] : "0", right = i < partsB.count ? partsB[i] : "0"
            if left.count != right.count { return left.count < right.count ? -1 : 1 }
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    /// The version, then the build number if both have one, then the date.
    static func compare(version a: String, build aBuild: String?, date aDate: String,
                        version b: String, build bBuild: String?, date bDate: String) -> Int {
        let byVersion = compare(a, b)
        if byVersion != 0 { return byVersion }
        if let aBuild, let bBuild, !aBuild.isEmpty, !bBuild.isEmpty {
            let byBuild = compare(aBuild, bBuild)
            if byBuild != 0 { return byBuild }
        }
        if !aDate.isEmpty, !bDate.isEmpty, aDate != bDate { return aDate < bDate ? -1 : 1 }
        return 0
    }

    static func compare(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Int {
        compare(version: a.version, build: a.facts?.build, date: a.date, version: b.version, build: b.facts?.build, date: b.date)
    }

    /// true when a is newer than b.
    static func newer(_ a: String, than b: String) -> Bool { compare(a, b) > 0 }
}
