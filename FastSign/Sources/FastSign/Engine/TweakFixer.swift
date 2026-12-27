import Foundation

/// Fixes tweaked apps that would crash right away.
///
/// 1. Old arm64e code gets one bit changed, or iOS 26 won't load it. LiveContainer and Feather do that too.
/// 2. Tweaks that look for a library where a jailbreak would have it get the copy inside the app instead.
/// 3. If the app needs its Frameworks folder but doesn't look there, now it does.
/// 4. If a library isn't in the app at all, we stop, because the app would only crash. Except for Cydia Substrate,
///    because we have ElleKit for that.
/// 5. The real Cydia Substrate crashes some tweaks on iOS 26, so ElleKit replaces it. Not if a tweak patches functions
///    though. iOS doesn't allow that, and the real one just gives up, while ElleKit leaves the function broken and the
///    app closes.
///
/// This only changes the list of what to load. If there's no room for that, we stop.
enum TweakFixer {
    struct Report {
        var log: [String] = []
        var notes: [String] = []
        /// Relative paths whose headers changed.
        var changed: [String] = []
    }

    static let elleKitInstallName = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
    /// Where an added ElleKit goes, relative to the app.
    static let elleKitFramework = "Frameworks/CydiaSubstrate.framework"
    static let elleKitBinary = elleKitFramework + "/CydiaSubstrate"
    static let elleKitNote = "Added ElleKit so its tweak can run."

    /// Our ElleKit, see scripts/third-party.sh. nil on Linux, the tests bring their own.
    static func bundledElleKit() -> URL? {
        #if os(iOS)
        return Bundle.module.url(forResource: "CydiaSubstrate", withExtension: nil, subdirectory: "ElleKit")
        #else
        return nil
        #endif
    }

    /// Cydia Substrate, whatever it's called this time.
    static func isSubstrate(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let last = parts.last?.lowercased() else { return false }
        if last.hasPrefix("libsubstrate") { return true }
        return last == "cydiasubstrate" && parts.count >= 2 && parts[parts.count - 2].lowercased() == "cydiasubstrate.framework"
    }

    /// The Info.plist for ElleKit's framework. Without one zsign won't sign it and iOS won't take it.
    static var elleKitInfo: [String: Any] { [
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": "CydiaSubstrate",
        "CFBundleIdentifier": "dev.fastsign.CydiaSubstrate",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "CydiaSubstrate",
        "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": "12.0",
    ] }

    // MARK: - Paths

    /// Libraries that are in /usr/lib on a jailbroken phone and nowhere on a normal one.
    static let jailbreakLibs = ["libsubstrate", "libsubstitute", "libhooker", "librocketbootstrap", "libmryipc",
                                "libellekit", "libblackjack", "libcephei", "libcrashreport", "libactivator",
                                "libapplist", "libcolorpicker", "libsparkapplist", "libgcuniversal"]

    /// The rootful form of a jailbreak-only load path, or nil when it isn't one.
    static func jailbreakPath(_ path: String) -> String? {
        for prefix in ["/private/var/jb", "/var/jb", "/private/preboot/jb"] where path.hasPrefix(prefix + "/") {
            return String(path.dropFirst(prefix.count))
        }
        if path.hasPrefix("/Library/") || path.hasPrefix("/usr/local/lib/") || path.hasPrefix("/usr/lib/TweakInject/") {
            return path
        }
        if path.hasPrefix("/usr/lib/") {
            let name = (path as NSString).lastPathComponent.lowercased()
            if jailbreakLibs.contains(where: { name.hasPrefix($0) }) { return path }
        }
        return nil
    }

    /// `a/b/../c` to `a/c`; nil when it climbs out of the app.
    static func normalise(_ path: String) -> String? {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if parts.isEmpty { return nil }; parts.removeLast(); continue }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    static func dirname(_ rel: String) -> String {
        guard let i = rel.lastIndex(of: "/") else { return "" }
        return String(rel[..<i])
    }

    static func join(_ dir: String, _ rest: String) -> String { dir.isEmpty ? rest : dir + "/" + rest }

    /// Code that runs in the app's own process: not inside a nested .app or .appex.
    static func isMainScope(_ rel: String) -> Bool {
        !rel.split(separator: "/").dropLast().contains { $0.hasSuffix(".appex") || $0.hasSuffix(".app") }
    }

    /// The calls that change code in memory. MSHookMessageEx isn't one of them, that's only for Objective-C methods.
    static let patchCalls = ["MSHookFunction", "MSHookMemory"]

    /// Whether a file has any of these names in it.
    static func mentions(_ url: URL, _ names: [String]) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            return names.contains { (name: String) in memmem(base, bytes.count, name, name.utf8.count) != nil }
        }
    }

    // MARK: - Run

    /// `mentions` looks for names in a file. Burrow needs that, because its files aren't really there. `yours` are the
    /// libraries that come from someone's own tweaks.
    static func run(app: URL, remove: [String], elleKit: URL? = nil, yours: Set<String> = [],
                    mentions: (URL, [String]) throws -> Bool = TweakFixer.mentions) throws -> Report {
        var report = Report()
        let removed = { (rel: String) in remove.contains { rel == $0 || rel.hasPrefix($0 + "/") } }

        // Every Mach-O that will be signed, headers only.
        var files: [String: MachOEdit.File] = [:]
        let tree = FileTree.list(app.path)
        for (rel, kind) in tree where kind == .file && !removed(rel) {
            let url = app.appendingPathComponent(rel)
            guard MachOEdit.looksLikeMachO(url), let file = MachOEdit.read(url) else { continue }
            files[rel] = file
        }
        let rels = files.keys.sorted()
        let mainScope = rels.filter(isMainScope)

        // 1. arm64e.old.
        for rel in rels where MachOEdit.fixLegacyArm64e(&files[rel]!) {
            report.log.append("Tweak fix: marked the arm64e slice of \(rel) as current ABI (arm64e.old, iOS 26).")
        }

        // Where that library is inside the app. Frameworks first, then the app's own folder.
        func locate(_ path: String) -> String? {
            func find(_ suffix: String) -> String? {
                let hits = mainScope.filter { $0 == suffix || $0.hasSuffix("/" + suffix) }
                return hits.first { $0 == "Frameworks/" + suffix } ?? hits.first { $0 == suffix } ?? hits.first
            }
            let parts = path.split(separator: "/").map(String.init)
            var want: [String] = []
            if let fw = parts.lastIndex(where: { $0.hasSuffix(".framework") }), let bin = parts.last {
                want.append(parts[fw] + "/" + bin)
            } else if let name = parts.last {
                want.append(name)
            }
            // libsubstrate.dylib is CydiaSubstrate under another name on every jailbreak.
            if want.contains(where: { $0.hasPrefix("libsubstrate") }) { want.append("CydiaSubstrate.framework/CydiaSubstrate") }
            if want.contains("CydiaSubstrate.framework/CydiaSubstrate") { want.append("libsubstrate.dylib") }
            return want.lazy.compactMap(find).first
        }
        func reference(_ rel: String) -> String {
            rel.hasPrefix("Frameworks/") ? "@rpath/" + rel.dropFirst("Frameworks/".count) : "@executable_path/" + rel
        }
        func refuseRoom(_ rel: String, _ error: Error) -> InstallFailure {
            let name = (rel as NSString).lastPathComponent
            return InstallFailure(title: "Couldn't prepare the app",
                                  reason: "\(name) needs a small fix to run on a stock device, but there's no room inside it for the change. The tweak needs rebuilding.",
                                  action: "Choose another file", log: "\(rel): \(error)")
        }

        // 2. Jailbreak paths that the IPA can satisfy.
        for rel in mainScope {
            let loads = Set(files[rel]!.slices.flatMap { $0.loads.map(\.name) }).sorted()
            for path in loads where jailbreakPath(path) != nil {
                guard let target = locate(jailbreakPath(path)!), target != rel else { continue }
                let new = reference(target)
                do { try MachOEdit.rewriteLoad(&files[rel]!, from: path, to: new) } catch { throw refuseRoom(rel, error) }
                report.log.append("Tweak fix: \(rel) loads \(path); pointed it at the bundled \(target) (\(new)).")
            }
        }

        // 3 and 4. Walk what the main executable loads, as dyld would.
        let info = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let exe = info["CFBundleExecutable"] as? String ?? ""
        func addFrameworksRpath() throws {
            do { try MachOEdit.addRpath(&files[exe]!, "@executable_path/Frameworks") } catch { throw refuseRoom(exe, error) }
            report.log.append("Tweak fix: added the rpath @executable_path/Frameworks to \(exe).")
        }
        var missing: [(loader: String, path: String)] = []
        /// Substrate loads that nothing in the app answers. `framesInPath`: it already looks in Frameworks.
        var substrate: [(loader: String, path: String, weak: Bool, framesInPath: Bool)] = []
        var needRpath = false
        let realApp = app.resolvingSymlinksInPath().path
        let links = Set(tree.lazy.filter { $0.kind == .link }.map(\.rel))
        func passesLink(_ rel: String) -> Bool {
            var path = rel
            while !path.isEmpty { if links.contains(path) { return true }; path = dirname(path) }
            return false
        }
        func canonical(_ rel: String) -> String? {
            if links.isEmpty || !passesLink(rel) { return files[rel] != nil ? rel : nil }
            let resolved = app.appendingPathComponent(rel).resolvingSymlinksInPath().path
            guard resolved.hasPrefix(realApp + "/") else { return nil }
            let resolvedRel = String(resolved.dropFirst(realApp.count + 1))
            return files[resolvedRel] != nil ? resolvedRel : nil
        }
        var visited: Set<String> = []
        if files[exe] != nil {
            func expand(_ rpath: String, declaredBy rel: String) -> String? {
                if rpath.hasPrefix("@executable_path/") || rpath == "@executable_path" {
                    return normalise(String(rpath.dropFirst("@executable_path".count)))
                }
                if rpath.hasPrefix("@loader_path/") || rpath == "@loader_path" {
                    return normalise(join(dirname(rel), String(rpath.dropFirst("@loader_path".count))))
                }
                return nil
            }
            func walk(_ rel: String, _ stack: [String]) {
                guard visited.insert(rel).inserted, let slice = files[rel]?.primary else { return }
                let stack = stack + slice.rpaths.compactMap { expand($0, declaredBy: rel) }
                for (path, weak) in slice.loads {
                    var hit: String?
                    if path.hasPrefix("@executable_path/") {
                        hit = normalise(String(path.dropFirst("@executable_path/".count))).flatMap(canonical)
                    } else if path.hasPrefix("@loader_path/") {
                        hit = normalise(join(dirname(rel), String(path.dropFirst("@loader_path/".count)))).flatMap(canonical)
                    } else if path.hasPrefix("@rpath/") {
                        let rest = String(path.dropFirst("@rpath/".count))
                        hit = stack.lazy.compactMap { normalise(join($0, rest)).flatMap(canonical) }.first
                        if hit == nil, let framework = normalise("Frameworks/" + rest).flatMap(canonical), isMainScope(rel) {
                            needRpath = true
                            hit = framework
                        }
                        // dyld also takes an image already loaded under that install name.
                        if hit == nil { hit = mainScope.first { files[$0]?.primary?.installName == path } }
                    } else if path.hasPrefix("/") {
                        if let jb = jailbreakPath(path) {
                            if isSubstrate(jb), isMainScope(rel) { substrate.append((rel, path, weak, stack.contains("Frameworks"))) }
                            else if !weak { missing.append((rel, path)) }
                        }
                        continue
                    }
                    if let hit { walk(hit, stack) }
                    else if path.hasPrefix("@rpath/libswift") { continue }   // the OS's Swift runtime (/usr/lib/swift)
                    else if isSubstrate(path), isMainScope(rel) { substrate.append((rel, path, weak, stack.contains("Frameworks"))) }
                    else if !weak, yours.contains(rel) { missing.append((rel, path)) }
                    else if !weak { report.log.append("Tweak check: \(rel) loads \(path), which FastSign can't find in the app.") }
                }
            }
            walk(exe, [])
            if needRpath { try addFrameworksRpath() }
        }
        // ElleKit fills in for a missing Substrate. Without ElleKit, we stop like for any other library.
        let elleKitFile = elleKit.flatMap { MachOEdit.read($0) }
        if elleKitFile == nil { missing += substrate.filter { !$0.weak }.map { ($0.loader, $0.path) } }
        if let first = missing.first {
            let lib = ((first.path as NSString).lastPathComponent as NSString).deletingPathExtension
            let loader = ((first.loader as NSString).lastPathComponent as NSString).deletingPathExtension
            let who = first.loader == exe ? "This app" : loader
            if yours.contains(first.loader) {
                throw InstallFailure(title: "\(loader) needs another file",
                                     reason: "It needs \(lib), which isn't in the app, so the app would close as soon as it opens. Add \(lib) in Customise too, or turn \(loader) off.",
                                     action: "Customise", log: missing.map { "\($0.loader) -> \($0.path)" }.joined(separator: "; "))
            }
            throw InstallFailure(title: "This app needs a jailbreak",
                                 reason: "\(who) needs \(lib), which only exists on jailbroken devices and isn't inside this IPA, so the app would close as soon as it opens.",
                                 action: "Choose another file",
                                 log: missing.map { "\($0.loader) -> \($0.path)" }.joined(separator: "; "))
        }

        // 4b. Point everything that wants Substrate at our framework. Only in memory for now, in case we still have to
        // stop.
        var addElleKit = false
        if !substrate.isEmpty, var elleKitCopy = elleKitFile {
            if files[elleKitBinary] == nil {
                // Check that the new name fits before we touch anything.
                do { try MachOEdit.setInstallName(&elleKitCopy, to: elleKitInstallName) } catch {
                    throw InstallFailure(title: "Couldn't prepare the app", reason: "FastSign's copy of ElleKit couldn't be prepared for this app.",
                                         action: "Choose another file", log: "ElleKit: \(error)")
                }
                addElleKit = true
            }
            var seen = Set<String>()
            for (loader, path, _, _) in substrate where path != elleKitInstallName && seen.insert(loader + "\n" + path).inserted {
                do { try MachOEdit.rewriteLoad(&files[loader]!, from: path, to: elleKitInstallName) } catch { throw refuseRoom(loader, error) }
                report.log.append("Tweak fix: \(loader) loads \(path); pointed it at \(elleKitInstallName).")
            }
            if substrate.contains(where: { !$0.framesInPath }),
               files[exe]?.primary?.rpaths.contains("@executable_path/Frameworks") == false {
                try addFrameworksRpath()
            }
        }

        // 5. The real Substrate or Substitute. You can tell by its name, ElleKit's starts with @rpath.
        let legacy = mainScope.filter { rel in
            guard visited.contains(rel), let id = files[rel]?.primary?.installName else { return false }
            let name = (id as NSString).lastPathComponent.lowercased()
            return id.hasPrefix("/") && (name == "cydiasubstrate" || name.hasPrefix("libsubstrate") || name.hasPrefix("libsubstitute"))
        }
        let patcher = legacy.isEmpty ? nil : try mainScope.first { rel in
            try visited.contains(rel) && !legacy.contains(rel) && files[rel]?.primary?.loads.contains { isSubstrate($0.name) } == true
                && mentions(app.appendingPathComponent(rel), patchCalls)
        }
        let kept = legacy.filter { rel in patcher != nil && isSubstrate(rel) && files[rel]?.primary?.isArm64 == true }
        if let patcher {
            for rel in kept { report.log.append("Tweak check: kept the original Cydia Substrate at \(rel): \(patcher) patches functions.") }
        }
        var swapped: [String] = []
        if let elleKit, elleKitFile != nil {
            // The framework keeps ElleKit's name. A plain libsubstrate.dylib is named after where it is.
            for rel in legacy where isSubstrate(rel) && !kept.contains(rel) {
                let url = app.appendingPathComponent(rel)
                let name = rel.hasSuffix("CydiaSubstrate.framework/CydiaSubstrate") ? elleKitInstallName : reference(rel)
                do {
                    try placeElleKit(elleKit, at: url, installName: name)
                    files[rel] = MachOEdit.read(url)
                    swapped.append(rel)
                    report.log.append("Tweak fix: replaced the original Cydia Substrate at \(rel) with ElleKit (iOS 26).")
                } catch {
                    throw InstallFailure(title: "Couldn't prepare the app", reason: "Swapping in ElleKit failed. Your storage may be full.",
                                         action: "Try Again", log: "\(rel): \(error)")
                }
            }
        }
        let left = legacy.filter { !swapped.contains($0) && !kept.contains($0) }
        if !left.isEmpty {
            report.log.append("Tweak check: original Cydia Substrate or Substitute in " + left.joined(separator: ", "))
            let what = left.allSatisfy { $0.lowercased().contains("substitute") } ? "Substitute" : "Cydia Substrate"
            report.notes.append("This app bundles an old version of \(what), which closes the app on launch on iOS 26 and later. If that happens, look for a version of the tweak made with ElleKit.")
        }

        // 4b again. Now write it, with an Info.plist so it gets signed.
        if addElleKit, let elleKit {
            let framework = app.appendingPathComponent(elleKitFramework, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
                try placeElleKit(elleKit, at: app.appendingPathComponent(elleKitBinary), installName: elleKitInstallName)
                let plist = framework.appendingPathComponent("Info.plist")
                let old = (try? Data(contentsOf: plist)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                if old?["CFBundleExecutable"] as? String != "CydiaSubstrate" || (old?["CFBundleIdentifier"] as? String ?? "").isEmpty {
                    try PropertyListSerialization.data(fromPropertyList: elleKitInfo, format: .xml, options: 0).write(to: plist, options: .atomic)
                }
            } catch {
                throw InstallFailure(title: "Couldn't prepare the app", reason: "Adding ElleKit failed. Your storage may be full.",
                                     action: "Free up space", log: "\(elleKitBinary): \(error)")
            }
            report.log.append("Tweak fix: added ElleKit as \(elleKitBinary) for " + Set(substrate.map(\.loader)).sorted().joined(separator: ", ") + ".")
            report.notes.append(elleKitNote)
        }

        // Write every changed header.
        for rel in rels where !swapped.contains(rel) {
            guard let file = files[rel], file.dirty else { continue }
            do { try MachOEdit.write(file, to: app.appendingPathComponent(rel)) } catch {
                throw InstallFailure(title: "Couldn't prepare the app", reason: "Writing a fix into \((rel as NSString).lastPathComponent) failed. Your storage may be full.",
                                     action: "Free up space", log: "\(rel): \(error)")
            }
            report.changed.append(rel)
        }
        report.changed += swapped
        if addElleKit { report.changed.append(elleKitBinary) }
        return report
    }

    /// Puts ElleKit at `url` under a new name. Goes through a temporary file, so it's never half there.
    static func placeElleKit(_ elleKit: URL, at url: URL, installName: String) throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".ellekit-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        try fm.copyItem(at: elleKit, to: tmp)
        guard var file = MachOEdit.read(tmp) else { throw MachOEdit.Failure(reason: "the ElleKit copy can't be read") }
        try MachOEdit.setInstallName(&file, to: installName)
        try MachOEdit.write(file, to: tmp)
        if (try? fm.attributesOfItem(atPath: url.path)) != nil {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }
}
