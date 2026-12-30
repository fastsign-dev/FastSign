import Foundation
import ZSign

/// A tweak from someone's own file, a .dylib or a .deb.
///
/// When it's picked, we take out what an app can use and put it in a folder that looks like the inside of an app. Signing
/// copies that into the app and tells the app to load it. TweakFixer runs after that, so a tweak that needs Cydia
/// Substrate gets ElleKit, like any other.
enum TweakPackage {
    /// What we found in the file. Saved next to it, so nobody has to read the libraries again.
    struct Info: Codable, Equatable {
        var name = ""
        /// The libraries the app has to load, relative to the app.
        var load: [String] = []
        /// What it needs that didn't come with it, "Orion.framework" or "libcephei.dylib".
        var needs: [String] = []
        /// What it brings, in case another tweak needs it.
        var has: [String] = []
        /// The bundle IDs it was made for. Empty if it's for every app, or doesn't say.
        var apps: [String] = []
    }

    enum Failure: Error, Equatable {
        case notATweak, damaged, notForPhones, zstd, tooBig, couldNotSave

        var message: String {
            switch self {
            case .notATweak: "There's no tweak in that file. Choose a .dylib or a .deb."
            case .damaged: "The file is damaged. Download it again."
            case .notForPhones: "It wasn't built for iPhone apps, so no app could load it. Look for an arm64 version."
            case .zstd: "FastSign can't open this kind of .deb. Unpack it and choose the .dylib inside."
            case .tooBig: "It's bigger than 200 MB. Choose a smaller one."
            case .couldNotSave: "FastSign couldn't save it. Your storage may be full."
            }
        }
    }

    static let infoFile = "tweak.json"
    private static let maxBytes = 200 << 20

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FastSign/Tweaks", isDirectory: true)
    }

    static func folder(_ id: String) -> URL {
        ReadyTweak.isReady(id) ? ReadyTweak.folder(id) : root.appendingPathComponent(id, isDirectory: true)
    }

    static func info(_ folder: URL) -> Info? {
        (try? Data(contentsOf: folder.appendingPathComponent(infoFile))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
    }

    // MARK: - From a file

    /// Saves what an app can use from `file` in `folder`. Leaves nothing there if it throws.
    static func save(_ file: URL, to folder: URL) throws -> Info {
        guard MachOEdit.fileSize(file) <= maxBytes else { throw Failure.tooBig }
        guard let data = try? Data(contentsOf: file) else { throw Failure.damaged }
        do { return try unpack(data, name: file.lastPathComponent, to: folder) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error as? Failure ?? Failure.couldNotSave
        }
    }

    private static func unpack(_ data: Data, name file: String, to folder: URL) throws -> Info {
        var contents = Contents()
        if data.starts(with: Data("!<arch>\n".utf8)) {
            contents = try openDeb(data)
        } else {
            // Chat apps like to add an ending of their own.
            var library = file
            while !library.lowercased().hasSuffix(".dylib"), library.contains(".") { library = (library as NSString).deletingPathExtension }
            if !library.lowercased().hasSuffix(".dylib") { library = (file as NSString).deletingPathExtension + ".dylib" }
            contents.files = ["Frameworks/" + library: data]
            contents.info.load = ["Frameworks/" + library]
        }
        guard !contents.info.load.isEmpty else { throw Failure.notATweak }
        for (path, content) in contents.files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url)
        }
        var info = contents.info
        info.load.sort()
        try check(folder, files: contents.files.keys.sorted(), info: &info)
        if info.name.isEmpty { info.name = title(file) }
        try JSONEncoder().encode(info).write(to: folder.appendingPathComponent(infoFile))
        return info
    }

    /// "MyTweak_1.2_iphoneos-arm64.deb" to "MyTweak".
    private static func title(_ file: String) -> String {
        let name = (file as NSString).deletingPathExtension
        return file.lowercased().hasSuffix(".deb") ? name.split(separator: "_").first.map(String.init) ?? name : name
    }

    /// Whether an app can load it at all, and what else it needs.
    private static func check(_ folder: URL, files: [String], info: inout Info) throws {
        var code: [String: MachOEdit.Slice] = [:]
        for path in files {
            guard let file = MachOEdit.read(folder.appendingPathComponent(path)) else { continue }
            code[path] = file.slices.first { $0.isArm64 && !$0.isArm64e && $0.isForPhones }
            guard info.load.contains(path) else { continue }
            guard file.slices.contains(where: { $0.filetype == MachOEdit.MH_DYLIB }) else { throw Failure.notATweak }
            if code[path] == nil { throw Failure.notForPhones }
        }
        guard info.load.allSatisfy({ code[$0] != nil }) else { throw Failure.notATweak }
        info.has = Set(files.filter { $0.hasPrefix("Frameworks/") }.compactMap(library)).sorted()
        var needs = Set<String>()
        for slice in code.values {
            for (path, weak) in slice.loads where !weak && isOutside(path) {
                if let name = library(path), !info.has.contains(name) { needs.insert(name) }
            }
        }
        info.needs = needs.sorted()
    }

    /// A library that has to come from somewhere. iOS has the others, and we have Substrate.
    private static func isOutside(_ path: String) -> Bool {
        if TweakFixer.isSubstrate(path) || path.hasPrefix("@rpath/libswift") { return false }
        return path.hasPrefix("@") || TweakFixer.jailbreakPath(path) != nil
    }

    /// "Orion.framework" or "libcephei.dylib", wherever it is.
    static func library(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        if let framework = parts.last(where: { $0.hasSuffix(".framework") }) { return String(framework) }
        return parts.last.flatMap { $0.hasSuffix(".dylib") ? String($0) : nil }
    }

    // MARK: - .deb

    private struct Contents {
        var files: [String: Data] = [:]
        var info = Info()
    }

    /// A .deb is an ar archive with two tar archives inside: one describes it, the other has the files.
    private static func openDeb(_ deb: Data) throws -> Contents {
        let bytes = [UInt8](deb)
        var at = 8, contents = Contents(), found = false, everyApp = false
        var apps = Set<String>()
        while at + 60 <= bytes.count {
            let name = text(bytes[at..<at + 16]).trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            guard let size = Int(text(bytes[at + 48..<at + 58]).trimmingCharacters(in: .whitespaces)), size >= 0,
                  size <= bytes.count - at - 60 else { throw Failure.damaged }
            let part = Array(bytes[at + 60..<at + 60 + size])
            at += 60 + size + size % 2
            if name.hasPrefix("control.tar") {
                // Only for its name, so never mind if we can't read it.
                for (path, data) in (try? openTar(unpacked(part))) ?? [] where path.last == "control" {
                    contents.info.name = field("Name", in: String(decoding: data, as: UTF8.self)) ?? ""
                }
            } else if name.hasPrefix("data.tar") {
                found = true
                for (path, data) in try openTar(unpacked(part)) {
                    switch place(path) {
                    case .load(let to): contents.files[to] = data; contents.info.load.append(to)
                    case .copy(let to): contents.files[to] = data
                    case .filter: if let ids = madeFor(data) { apps.formUnion(ids) } else { everyApp = true }
                    case nil: continue
                    }
                }
            }
        }
        guard found else { throw Failure.damaged }
        contents.info.load = Set(contents.info.load).sorted()
        contents.info.apps = everyApp ? [] : apps.sorted()
        return contents
    }

    private enum Place { case load(String), copy(String), filter }

    /// Where a file from a jailbroken phone goes in an app. nil: an app can't use it, like its page in Settings.
    private static func place(_ path: [String]) -> Place? {
        var path = path[...]
        if path.first == "private" { path = path.dropFirst() }
        if path.starts(with: ["var", "jb"]) { path = path.dropFirst(2) }
        guard let name = path.last, !name.hasPrefix("._"), name != ".DS_Store" else { return nil }
        let folder = Array(path.dropLast())
        if folder == ["Library", "MobileSubstrate", "DynamicLibraries"] || folder == ["usr", "lib", "TweakInject"] {
            if name.hasSuffix(".dylib") { return .load("Frameworks/" + name) }
            if name.hasSuffix(".plist") { return .filter }
        }
        if path.starts(with: ["Library", "Frameworks"]), path.count > 3 {
            return .copy("Frameworks/" + path.dropFirst(2).joined(separator: "/"))
        }
        if folder == ["usr", "lib"] || folder == ["usr", "local", "lib"], name.hasSuffix(".dylib") { return .copy("Frameworks/" + name) }
        // Pictures and texts. Tweaks look for them next to the app's own.
        if path.starts(with: ["Library"]), !path.contains("PreferenceBundles"),
           let bundle = folder.firstIndex(where: { $0.hasSuffix(".bundle") }), folder[bundle] != "Settings.bundle" {
            return .copy(path.dropFirst(bundle).joined(separator: "/"))
        }
        return nil
    }

    /// The bundle IDs in a tweak's filter. nil if it goes into every app, or picks them another way.
    private static func madeFor(_ plist: Data) -> [String]? {
        let filter = ((try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any])?["Filter"] as? [String: Any]
        guard let filter, filter.keys.allSatisfy({ $0 == "Bundles" || $0 == "Mode" }), let ids = filter["Bundles"] as? [String],
              !ids.contains(where: { ["com.apple.uikit", "com.apple.foundation", "com.apple.security"].contains($0.lowercased()) }) else { return nil }
        return ids
    }

    private static func field(_ name: String, in control: String) -> String? {
        control.split(whereSeparator: \.isNewline).first { $0.hasPrefix(name + ":") }
            .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }

    private static func unpacked(_ bytes: [UInt8]) throws -> [UInt8] {
        if bytes.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) { throw Failure.zstd }
        // Not packed at all.
        if bytes.count > 262, Array(bytes[257..<262]) == Array("ustar".utf8) { return bytes }
        var size = 0
        guard let raw = bytes.withUnsafeBytes({ fs_unpack($0.baseAddress, $0.count, maxBytes, &size) }) else { throw Failure.damaged }
        defer { zs_free(raw) }
        return [UInt8](UnsafeRawBufferPointer(start: raw, count: size))
    }

    /// The files in a tar archive. Leaves out links and anything that would end up outside.
    private static func openTar(_ tar: [UInt8]) throws -> [(path: [String], data: Data)] {
        var files: [(path: [String], data: Data)] = []
        var at = 0
        var longName: String?
        while at + 512 <= tar.count, tar[at] != 0 {
            let head = tar[at..<at + 512]
            func part(_ from: Int, _ count: Int) -> ArraySlice<UInt8> { head[at + from..<at + from + count] }
            guard let size = Int(text(part(124, 12)).trimmingCharacters(in: .whitespaces), radix: 8), size >= 0,
                  size <= tar.count - at - 512 else { throw Failure.damaged }
            let content = tar[at + 512..<at + 512 + size]
            let type = head[at + 156]
            let prefix = text(part(257, 6)) == "ustar" ? text(part(345, 155)) : ""
            let name = longName ?? (prefix.isEmpty ? "" : prefix + "/") + text(part(0, 100))
            at += 512 + (size + 511) / 512 * 512
            longName = nil
            switch type {
            case UInt8(ascii: "L"): longName = text(content)       // GNU's way to write a long name: the next file's
            case UInt8(ascii: "x"):
                // The other way: "30 path=Library/...\n".
                longName = String(decoding: content, as: UTF8.self).split(separator: "\n").lazy
                    .compactMap { line in line.range(of: " path=").map { String(line[$0.upperBound...]) } }.first
            case 0, UInt8(ascii: "0"):
                let path = name.split(separator: "/").map(String.init).filter { $0 != "." }
                if !path.isEmpty, !path.contains("..") { files.append((path, Data(content))) }
            default: continue
            }
        }
        return files
    }

    // MARK: - Into the app

    /// A tweak to put into the app that's being signed.
    struct Source: Hashable, Sendable {
        var name: String
        var folder: URL
    }

    struct Added {
        var log: [String] = []
        /// Its libraries, relative to the app.
        var files: Set<String> = []
    }

    /// Copies them into the app and tells the app to load them.
    static func add(_ tweaks: [Source], to app: URL) throws -> Added {
        var added = Added()
        guard !tweaks.isEmpty else { return added }
        let fm = FileManager.default
        let plist = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        guard let name = plist?["CFBundleExecutable"] as? String, var executable = MachOEdit.read(app.appendingPathComponent(name)) else {
            throw InstallFailure(title: "Couldn't prepare the app", reason: "FastSign can't add a tweak to this app. Turn your tweaks off in Customise.",
                                 action: "Customise", log: "can't read the executable")
        }
        let loaded = Set(executable.primary?.loads.map { ($0.name as NSString).lastPathComponent } ?? [])
        var brought: [String: String] = [:]       // "libflex.dylib" -> where it is in the app now

        for tweak in tweaks {
            guard let info = info(tweak.folder) else {
                throw InstallFailure(title: "Couldn't prepare the app", reason: "\(tweak.name) is missing. Add it again in Customise.",
                                     action: "Customise", log: tweak.folder.path)
            }
            let files = FileTree.list(tweak.folder.path).filter { $0.kind == .file && $0.rel != infoFile }.map(\.rel).sorted()
            // Whole bundles at once, so nothing of an older one stays behind.
            var whole = Set<String>()
            for file in files { whole.insert(file.split(separator: "/").prefix(file.hasPrefix("Frameworks/") ? 2 : 1).joined(separator: "/")) }
            var moved: [String: String] = [:]
            for item in whole.sorted() {
                // The app may have this tweak already, and not always in Frameworks. Yours goes in its place.
                let file = (item as NSString).lastPathComponent
                let old = item.hasSuffix(".dylib") && loaded.contains(file) ? FileTree.list(app.path).first { entry in
                    entry.kind == .file && TweakFixer.isMainScope(entry.rel) && (entry.rel as NSString).lastPathComponent == file
                }?.rel : nil
                let to = old ?? item, url = app.appendingPathComponent(to)
                do {
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                    try fm.copyItem(at: tweak.folder.appendingPathComponent(item), to: url)
                } catch {
                    throw InstallFailure(title: "Couldn't prepare the app", reason: "Adding \(tweak.name) failed. Your storage may be full.",
                                         action: "Free up space", log: "\(to): \(error)")
                }
                if old != nil { moved[item] = to; added.log.append("Tweak: replaced the app's own \(to) with yours.") }
                if to.hasPrefix("Frameworks/"), let library = library(to) { brought[library] = to }
            }
            for file in files where MachOEdit.looksLikeMachO(tweak.folder.appendingPathComponent(file)) { added.files.insert(moved[file] ?? file) }
            for library in info.load where moved[library] == nil && !loaded.contains((library as NSString).lastPathComponent) {
                // Weak, so if iOS can't find it, the app still opens.
                do { try MachOEdit.addLoad(&executable, "@executable_path/" + library, weak: true) } catch {
                    throw InstallFailure(title: "Couldn't prepare the app", reason: "This app has no room for \(tweak.name). Turn it off in Customise.",
                                         action: "Customise", log: "\(name): \(error)")
                }
            }
            added.log.append("Tweak: added \(tweak.name) (\(info.load.joined(separator: ", "))).")
        }

        do {
            try MachOEdit.write(executable, to: app.appendingPathComponent(name))
            // They still look where a jailbreak would have put them. TweakFixer only knows the usual names for those.
            for path in added.files.sorted() {
                let url = app.appendingPathComponent(path)
                guard var file = MachOEdit.read(url) else { continue }
                for load in Set(file.slices.flatMap { $0.loads.map(\.name) }).sorted() where load.hasPrefix("/") && !TweakFixer.isSubstrate(load) {
                    guard !load.hasPrefix("/System/"), let library = library(load), let to = brought[library], to != path else { continue }
                    let inside = to.hasSuffix(".framework") ? to + "/" + (load as NSString).lastPathComponent : to
                    try MachOEdit.rewriteLoad(&file, from: load, to: "@executable_path/" + inside)
                }
                try MachOEdit.write(file, to: url)
            }
        } catch {
            throw InstallFailure(title: "Couldn't prepare the app", reason: "Your tweaks couldn't be added to this app. Turn them off in Customise.",
                                 action: "Customise", log: "\(error)")
        }
        return added
    }
}
