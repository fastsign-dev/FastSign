import Foundation

// The engine's half of Customise and Install a Copy.

/// Bundle ID and version rules for the Customise editor.
enum CustomiseRules {
    /// Apple's rules: letters, numbers, hyphens and dots, at least two parts, none of them empty.
    static func isValidBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 155, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else { return false }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "." }
    }

    /// CFBundleShortVersionString: one to four dot-separated numbers ("21.50.4").
    static func isValidVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), version.count <= 24 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }
}

/// Install a Copy: a distinct name and a bundle ID nobody else uses.
enum CopyNaming {
    /// The name to use when reinstalling, or nil for the app's own. One you picked wins. Otherwise keep what the
    /// installed copy is called, if that's different from `original`.
    static func reinstall(remembered: String?, installed: String, original: String?) -> String? {
        remembered ?? (installed == original ? nil : installed)
    }

    /// The first free number for a copy, from 2. `taken` is every bundle ID in use.
    static func next(bundleID: String, name: String, taken: Set<String>) -> (bundleID: String, name: String) {
        let used = Set(taken.map { $0.lowercased() })
        for n in 2...99 {
            let id = "\(bundleID).\(n)"
            if !used.contains(id.lowercased()), CustomiseRules.isValidBundleID(id) { return (id, "\(name) \(n)") }
        }
        let tail = String(UUID().uuidString.prefix(6)).lowercased()
        return ("\(bundleID).c\(tail)", "\(name) \(tail.uppercased())")
    }
}

/// An icon someone picked, as plain PNGs. InfoPlistEditor puts them in the app.
enum CustomIcon {
    /// File name and size. The last two are for iPads.
    static let files: [(name: String, pixels: Int)] = [
        ("FSIcon60x60@2x.png", 120),
        ("FSIcon60x60@3x.png", 180),
        ("FSIcon76x76@2x~ipad.png", 152),
        ("FSIcon83.5x83.5@2x~ipad.png", 167),
    ]
    /// The base names iOS looks up (it adds @2x, @3x and ~ipad itself).
    static let phoneNames = ["FSIcon60x60"]
    static let padNames = ["FSIcon60x60", "FSIcon76x76", "FSIcon83.5x83.5"]
    /// A 180 px copy for FastSign's own screens (Library, Customise).
    static let preview = "preview.png"
    /// As big as it came, up to 1024 px, for the install screen. Icons picked in older versions don't have it.
    static let large = "large.png"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FastSign/Icons", isDirectory: true)
    }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// True when every file the app needs is there.
    static func isComplete(_ folder: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
    }
}

/// Which app has which App Group, for each team. Two apps with the same group would share their data, and nobody wants
/// that. An app keeps the ones it had, a new app gets free ones, and a copy never gets the original's.
struct AppGroupLedger: Codable, Equatable, Sendable {
    /// team > bundle ID (lower case) > the app's own group > the one it got.
    var teams: [String: [String: [String: String]]] = [:]

    init() {}

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FastSign/app-groups.json")
    }

    static func load() -> AppGroupLedger {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AppGroupLedger.self, from: $0) } ?? AppGroupLedger()
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }

    /// Who owns each profile group on this team.
    func owners(team: String) -> [String: String] {
        var owners: [String: String] = [:]
        for (bundle, map) in (teams[team] ?? [:]).sorted(by: { $0.key < $1.key }) {
            for group in map.values where owners[group] == nil { owners[group] = bundle }
        }
        return owners
    }

    struct Allocation: Equatable {
        var map: [String: String] = [:]          // app's group -> profile group
        var log: [String] = []
        var dropped: [String] = []
    }

    /// Picks groups for an app and remembers them.
    ///
    /// - If the profile has the app's own group, it keeps that.
    /// - If it had one before, it gets that again, so its data is still there after an update.
    /// - Everything else goes into one group. A profile only has a few, and some apps want four.
    /// - If they're all taken, it gets the one with the fewest apps in it. Never the original's, if this is a copy.
    mutating func allocate(appGroups: [String], profileGroups: [String], team: String, finalID: String,
                           originalID: String) -> Allocation {
        var result = Allocation()
        let app = finalID.lowercased(), original = originalID.lowercased()
        let explicit = profileGroups.filter { !$0.contains("*") }
        let patterns = profileGroups.filter { $0.contains("*") }
        var mine = (teams[team]?[app] ?? [:]).filter { explicit.contains($0.value) }
        var rest: [String] = []
        for group in appGroups where result.map[group] == nil && !rest.contains(group) {
            if explicit.contains(group) || patterns.contains(where: { Entitlements.matches(pattern: $0, value: group) }) {
                result.map[group] = group
                if explicit.contains(group) { mine[group] = group }
            } else if let had = mine[group] {
                result.map[group] = had
                result.log.append("App Group \(group) -> \(had) (kept).")
            } else {
                rest.append(group)
            }
        }
        if !rest.isEmpty {
            // Who else has each group: other apps' entries only, whatever this one was given.
            let others = (teams[team] ?? [:]).filter { $0.key != app }
            func holders(_ group: String) -> [String] { others.filter { $0.value.values.contains(group) }.map(\.key).sorted() }
            let own = appGroups.compactMap { result.map[$0] }.first ?? mine.values.sorted().first
            var pick = own
            var how = ""
            if pick == nil { pick = explicit.first { holders($0).isEmpty } }
            if pick == nil {
                pick = explicit.filter { !holders($0).contains(original) }
                    .min { (holders($0).count, explicit.firstIndex(of: $0)!) < (holders($1).count, explicit.firstIndex(of: $1)!) }
                if let pick { how = ", shared with \(holders(pick).joined(separator: " and ")): the profile has no free group" }
            }
            for group in rest {
                if let pick {
                    result.map[group] = pick
                    mine[group] = pick
                    result.log.append("App Group \(group) -> \(pick)\(how).")
                } else {
                    result.dropped.append(group)
                    result.log.append("Dropped App Group \(group): the profile has no group left for it.")
                }
            }
        }
        if !mine.isEmpty { teams[team, default: [:]][app] = mine }
        return result
    }
}

/// The name in other languages. Without this, a renamed app still has its old name on a French phone.
enum LocalizedNames {
    @discardableResult
    static func rename(app: URL, to name: String) throws -> [String] {
        var log: [String] = []
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
        let files = items.filter { $0.pathExtension == "lproj" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { (url: $0.appendingPathComponent("InfoPlist.strings"), rel: $0.lastPathComponent + "/InfoPlist.strings") }
            .filter { fm.fileExists(atPath: $0.url.path) }
        // Big apps have a hundred languages, each its own file.
        for (file, renamed) in zip(files, concurrently(files.count) { try renameStrings(files[$0].url, file: files[$0].rel, name: name) }) {
            if try renamed.get() { log.append("\(file.rel): CFBundleDisplayName -> \(name)") }
        }
        let table = app.appendingPathComponent("InfoPlist.loctable")
        if fm.fileExists(atPath: table.path) {
            try InfoPlistEditor.edit(table, file: "InfoPlist.loctable") { languages in
                var changed = false
                for (lang, value) in languages {
                    guard var strings = value as? [String: Any], strings["CFBundleDisplayName"] != nil || strings["CFBundleName"] != nil,
                          strings["CFBundleDisplayName"] as? String != name else { continue }
                    strings["CFBundleDisplayName"] = name
                    languages[lang] = strings
                    changed = true
                }
                if changed { log.append("InfoPlist.loctable: CFBundleDisplayName -> \(name)") }
                return changed
            }
        }
        return log
    }

    /// `body` for 0..<count on every core, results in order.
    private static func concurrently<T: Sendable>(_ count: Int, _ body: @Sendable (Int) throws -> T) -> [Result<T, Error>] {
        [Result<T, Error>?](unsafeUninitializedCapacity: count) { buffer, filled in
            buffer.initialize(repeating: nil)
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: count) { index in slots[index] = Result { try body(index) } }
            filled = count
        }.map { $0! }
    }

    /// One of those files. Stays the same format it was. If it doesn't have the name in it, it's left alone.
    static func renameStrings(_ url: URL, file: String, name: String) throws -> Bool {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw InfoPlistEditor.Failure(file: file, reason: "Couldn't read the strings file")
        }
        var format = PropertyListSerialization.PropertyListFormat.openStep
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
              var dict = obj as? [String: Any] else {
            // Not readable as strings: leave it rather than fail the install over a translation.
            return false
        }
        guard dict["CFBundleDisplayName"] != nil || dict["CFBundleName"] != nil,
              dict["CFBundleDisplayName"] as? String != name else { return false }
        dict["CFBundleDisplayName"] = name
        let out: Data
        if format == .binary || format == .xml {
            do { out = try PropertyListSerialization.data(fromPropertyList: dict, format: format, options: 0) } catch {
                throw InfoPlistEditor.Failure(file: file, reason: "Couldn't encode the strings file")
            }
        } else {
            out = text(dict.compactMapValues { $0 as? String }, utf16: data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]))
        }
        do { try out.write(to: url, options: .atomic) } catch {
            throw InfoPlistEditor.Failure(file: file, reason: "Couldn't write the strings file (storage full?)")
        }
        return true
    }

    /// `"key" = "value";` lines, keys sorted, quotes, backslashes and newlines escaped.
    static func text(_ strings: [String: String], utf16: Bool) -> Data {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        let body = strings.keys.sorted().map { "\(quoted($0)) = \(quoted(strings[$0]!));" }.joined(separator: "\n") + "\n"
        guard utf16 else { return Data(body.utf8) }
        var out = Data([0xFF, 0xFE])
        for unit in body.utf16 { out.append(UInt8(unit & 0xFF)); out.append(UInt8(unit >> 8)) }
        return out
    }
}
