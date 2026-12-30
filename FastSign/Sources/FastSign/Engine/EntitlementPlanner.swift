import Foundation

/// What happens to each bundle: its new ID, what it's allowed to do, its App Groups, and what gets removed.
struct SigningPlan {
    struct BundlePlan {
        var relativePath: String          // "/" = the app, else "PlugIns/X.appex"
        var originalID: String
        var finalID: String
        var entitlements: [String: Any]
    }

    var bundles: [BundlePlan] = []
    var remove: [String] = []             // nested bundles to delete
    var groupMap: [String: String] = [:]  // app's group -> profile's group
    var finalBundleID: String
    var log: [String] = []
    /// The signing team, for Info.plist's AppIdentifierPrefix. Empty in hand-built test plans.
    var teamID = ""
    /// The ledger with this app's groups recorded, for the caller to save.
    var groupLedger = AppGroupLedger()
}

enum EntitlementPlanner {
    /// Keys we always set ourselves.
    static let managed: Set<String> = [
        "application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups", "get-task-allow",
        "com.apple.security.application-groups",
    ]

    /// Permissions iOS has turned an app down for. We drop anything the profile doesn't have anyway, but these get a
    /// line in the log. Add to this when you find another one.
    static let installBlocklist: [String: String] = [
        "com.apple.developer.media-device-discovery-extension": "Feather #481",
    ]

    /// Blocklisted keys that survived into the plan because the profile grants them.
    static func riskyKept(_ plan: SigningPlan) -> [String] {
        Array(Set(plan.bundles.flatMap { $0.entitlements.keys.filter { installBlocklist[$0] != nil } })).sorted()
    }

    /// Extension points that can't work without entitlements a profile may lack.
    static let needs: [String: String] = [
        "com.apple.networkextension.packet-tunnel": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.app-proxy": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.dns-proxy": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.filter-data": "com.apple.developer.networking.networkextension",
        "com.apple.networkextension.filter-control": "com.apple.developer.networking.networkextension",
        "com.apple.fileprovider-nonui": "com.apple.security.application-groups",
        "com.apple.fileprovider-actionsui": "com.apple.security.application-groups",
    ]

    struct NestedBundle {
        var relativePath: String
        var info: [String: Any]
        var executable: URL?
        var isExtension: Bool { relativePath.hasSuffix(".appex") }
    }

    /// Lists .app/.appex bundles (not frameworks) under the app, deepest last.
    static func nestedBundles(app: URL) -> [NestedBundle] {
        var found: [NestedBundle] = []
        func add(_ dir: URL, rel: String) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { return }
            let exe = (info["CFBundleExecutable"] as? String).map { dir.appendingPathComponent($0) }
            found.append(NestedBundle(relativePath: rel, info: info, executable: exe))
        }
        add(app, rel: "/")
        for (rel, _) in FileTree.list(app.path) where ["appex", "app"].contains((rel as NSString).pathExtension) {
            add(app.appendingPathComponent(rel), rel: rel)
        }
        return found
    }

    /// `fillMissing`: if an app doesn't say what it needs, give it what the profile has. Not for our own update, that
    /// keeps exactly what it had. `opensGroup`: what opensGroup(app:mentions:) said. `whole`: the apps that keep their
    /// whole App ID (InstallLedger.whole).
    static func plan(app: URL, profile: ProvisioningProfile, options: SignOptions, ledger: AppGroupLedger = AppGroupLedger(),
                     fillMissing: Bool = true, opensGroup: Bool = false, whole: Set<String> = []) -> SigningPlan {
        let team = profile.teamID
        let bundles = nestedBundles(app: app)
        let mainInfo = bundles.first?.info ?? [:]
        let originalMain = mainInfo["CFBundleIdentifier"] as? String ?? ""

        // A profile for one App ID doesn't mean one app. The app keeps its own bundle ID, so you can install as many as
        // you like.
        var finalMain = options.bundleID ?? originalMain
        if options.secondCopy && options.bundleID == nil { finalMain = originalMain + ".copy" }
        var plan = SigningPlan(finalBundleID: finalMain)
        plan.teamID = team
        if let explicit = profile.explicitBundleID {
            plan.log.append("Explicit profile (\(explicit)): keeping the bundle ID \(finalMain), application-identifier from the profile.")
        } else if !Entitlements.matches(pattern: profile.applicationIdentifier, value: "\(team).\(finalMain)") {
            plan.log.append("The profile covers only some IDs: keeping the bundle ID \(finalMain), signed with an application-identifier it covers.")
        }
        let whole = whole.contains(finalMain.lowercased())
        if profile.isWildcard, whole { plan.log.append("Signed with the whole App ID, like the copy that's installed.") }

        // What to leave out. Can be a path, a folder's name, the store's name for it or a bundle ID.
        var remove = Set(options.removeExtensions.map { name in
            if name.contains("/") { return name }
            let hit = bundles.first { bundle in
                bundle.relativePath != "/" && (bundle.relativePath.hasSuffix("/" + name)
                    || ((bundle.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension == name
                    || (bundle.info["CFBundleIdentifier"] as? String) == name)
            }
            return hit?.relativePath ?? "PlugIns/" + name
        })
        for bundle in bundles where bundle.relativePath != "/" {
            let rel = bundle.relativePath
            let top = rel.split(separator: "/").first.map(String.init) ?? ""
            let removedWhole = ["AppClips", "Watch", "com.apple.WatchPlaceholder"].contains(top)
            if removedWhole || rel.contains("_WatchKitStub") {
                remove.insert(removedWhole ? top : rel)
                continue
            }
            // Extensions stay in with these profiles too, signed with the same App ID as the app. Feather does that as
            // well. Widgets and share sheets keep working.
            if bundle.isExtension {
                let point = ((bundle.info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String)
                    ?? ((bundle.info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String) ?? ""
                if let key = needs[point], profile.entitlements[key] == nil {
                    remove.insert(rel)
                    plan.log.append("Removed \(rel): needs \(key), which the profile doesn't grant.")
                }
            }
        }
        // One whose Info.plist can't be read isn't in `bundles`, and goes just the same.
        for folder in BurrowSigner.watch
        where (try? FileManager.default.attributesOfItem(atPath: app.appendingPathComponent(folder).path))?[.type] as? FileAttributeType == .typeDirectory {
            remove.insert(folder)
        }
        plan.remove = remove.sorted()

        // App Groups: one mapping for every bundle, allocated per final bundle ID from the ledger.
        let kept = bundles.filter { bundle in
            !remove.contains { bundle.relativePath == $0 || bundle.relativePath.hasPrefix($0 + "/") }
        }
        var originals: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: bundles.map { bundle in
            (bundle.relativePath, bundle.executable.map { Entitlements.parse(ZS.inspectMachO($0).entitlements) } ?? [:])
        })
        var appGroups: [String] = []
        for bundle in kept {
            for group in originals[bundle.relativePath]?["com.apple.security.application-groups"] as? [String] ?? []
            where !appGroups.contains(group) {
                appGroups.append(group)
            }
        }
        // It can't say which group it wants, but it can look up which one it got, so any name will do.
        if fillMissing, opensGroup, appGroups.isEmpty, profile.appGroups.contains(where: { $0 != "*" }), !originalMain.isEmpty {
            appGroups = ["group." + originalMain]
            plan.log.append("/: its code uses an App Group but doesn't say which, so it gets one from the profile.")
        }
        plan.groupLedger = ledger
        if !appGroups.isEmpty {
            let allocation = plan.groupLedger.allocate(appGroups: appGroups, profileGroups: profile.appGroups.filter { $0 != "*" },
                                                       team: team, finalID: finalMain, originalID: originalMain)
            plan.groupMap = allocation.map
            plan.log += allocation.log
        }
        // Tools that patch an app often lose its permissions. A real App Store app always has some, so if there are
        // none at all, something ate them.
        if fillMissing {
            for bundle in kept where originals[bundle.relativePath]?.isEmpty != false && bundle.executable != nil {
                let main = bundle.relativePath == "/"
                var assumed = main ? unstated(profile: profile, bundleID: originalMain) : [:]
                if !appGroups.isEmpty { assumed["com.apple.security.application-groups"] = appGroups }
                guard !assumed.isEmpty else { continue }
                originals[bundle.relativePath] = assumed
                plan.log.append("\(bundle.relativePath): its code doesn't say what it's allowed to do, so it gets "
                    + (main ? "what the profile grants" : "the app's App Groups") + ": \(assumed.keys.sorted().joined(separator: ", ")).")
            }
        }

        for bundle in kept {
            let original = bundle.info["CFBundleIdentifier"] as? String ?? ""
            var final = original
            if bundle.relativePath == "/" {
                final = finalMain
            } else if !originalMain.isEmpty, original.hasPrefix(originalMain + ".") {
                final = finalMain + original.dropFirst(originalMain.count)
            }
            let granted = entitlements(for: final, original: originals[bundle.relativePath] ?? [:], profile: profile,
                                       groupMap: plan.groupMap, log: &plan.log, label: bundle.relativePath,
                                       notifications: options.notifications, renamed: (originalMain, finalMain), whole: whole)
            plan.bundles.append(.init(relativePath: bundle.relativePath, originalID: original, finalID: final,
                                      entitlements: granted))
        }
        return plan
    }

    /// What an app calls to open its App Group's folder.
    static let groupCall = "containerURLForSecurityApplicationGroupIdentifier"

    /// Some apps are shared unsigned, like Mond, so they can't say they want an App Group. True if that's the case and
    /// the code opens one anyway. `mentions` looks for names in a file (TweakFixer.run).
    static func opensGroup(app: URL, mentions: (URL, [String]) throws -> Bool) rethrows -> Bool {
        guard let info = (try? InfoPlistEditor.readDict(app.appendingPathComponent("Info.plist"))),
              let name = info["CFBundleExecutable"] as? String else { return false }
        let code = app.appendingPathComponent(name)
        return Entitlements.parse(ZS.inspectMachO(code).entitlements).isEmpty ? try mentions(code, [groupCall]) : false
    }

    /// Grants that change how an app behaves, or that need a value only the app knows.
    static let neverAssumed: Set<String> = [
        "com.apple.developer.default-data-protection",
        "com.apple.developer.devicecheck.appattest-environment",
        "com.apple.developer.ClassKit-environment",
        "com.apple.developer.icloud-container-environment",
        "com.apple.developer.icloud-container-development-container-identifiers",
        "com.apple.developer.system-extension.install",
    ]

    /// What to give an app that doesn't say. Everything in the profile, except wildcards. Those only say that any value
    /// is fine, not which one the app wants.
    static func unstated(profile: ProvisioningProfile, bundleID: String) -> [String: Any] {
        var assumed: [String: Any] = [:]
        for (key, value) in profile.entitlements where !managed.contains(key) && !neverAssumed.contains(key) {
            switch value {
            case let text as String where !text.contains("*"): assumed[key] = text
            case let list as [String] where !list.isEmpty && !list.contains { $0.contains("*") }: assumed[key] = list
            case let flag as Bool where flag: assumed[key] = true
            default: break
            }
        }
        let store = "com.apple.developer.ubiquity-kvstore-identifier"
        if (profile.entitlements[store] as? String)?.hasSuffix("*") == true, !bundleID.isEmpty {
            assumed[store] = "\(profile.teamID).\(bundleID)"
        }
        return assumed
    }

    /// The app wants a value and the profile has a wildcard. Use the app's value, with our team in front. nil if it
    /// doesn't fit.
    private static func fitted(_ value: String, to pattern: String, team: String, renamed: (from: String, to: String)) -> String? {
        if pattern == "*" { return value }
        var value = value
        if let dot = value.firstIndex(of: "."), value[..<dot].count == 10, pattern.hasPrefix(team + ".") {
            var rest = String(value[value.index(after: dot)...])
            if !renamed.from.isEmpty, rest == renamed.from || rest.hasPrefix(renamed.from + ".") {
                rest = renamed.to + rest.dropFirst(renamed.from.count)
            }
            value = team + "." + rest
        }
        return !value.contains("*") && Entitlements.matches(pattern: pattern, value: value) ? value : nil
    }

    /// What one bundle gets: our own keys first, then what the app wants and the profile allows.
    static func entitlements(for bundleID: String, original: [String: Any], profile: ProvisioningProfile,
                             groupMap: [String: String], log: inout [String], label: String,
                             notifications: Bool = true, renamed: (from: String, to: String) = ("", ""), whole: Bool = false) -> [String: Any] {
        let team = profile.teamID
        let profileGrants = profile.entitlements
        var result: [String: Any] = [:]
        let ownID = InstallAttempt.wholeAppID(profile: profile.applicationIdentifier, team: team, bundleID: bundleID)
        result["application-identifier"] = whole ? ownID : profile.applicationIdentifier
        result["com.apple.developer.team-identifier"] = team
        if let getTaskAllow = profileGrants["get-task-allow"] as? Bool { result["get-task-allow"] = getTaskAllow }

        // The app's own group first, for its extensions too, then the others with our team in front. Never TEAM.*.
        // iOS saves to the first one. If an extension has a different one there, it can't find the login, and
        // Instagram's notifications only say "You have a new notification".
        let mainID = renamed.to.isEmpty ? bundleID : renamed.to
        let allowedKeychain = profileGrants["keychain-access-groups"] as? [String] ?? ["\(team).*"]
        var keychain = ["\(team).\(mainID)"]
        for group in original["keychain-access-groups"] as? [String] ?? [] {
            var rewritten = group
            if let dot = group.firstIndex(of: "."), group[..<dot].count == 10 { rewritten = team + group[dot...] }
            if rewritten.contains("*") { continue }
            if !keychain.contains(rewritten) { keychain.append(rewritten) }
        }
        // Last, an extension's own group. It can have things in there from before.
        if !keychain.contains("\(team).\(bundleID)") { keychain.append("\(team).\(bundleID)") }
        var keychainAllowed = keychain.filter { group in
            allowedKeychain.contains { Entitlements.matches(pattern: $0, value: group) }
        }
        // Without TEAM.* in the profile, the app's own group is an App ID it covers.
        if keychainAllowed.isEmpty {
            let mainOwnID = InstallAttempt.wholeAppID(profile: profile.applicationIdentifier, team: team, bundleID: mainID)
            keychainAllowed = mainOwnID == ownID ? [ownID] : [mainOwnID, ownID]
        }
        result["keychain-access-groups"] = keychainAllowed

        let groups = (original["com.apple.security.application-groups"] as? [String] ?? []).compactMap { groupMap[$0] }
        if !groups.isEmpty {
            result["com.apple.security.application-groups"] = Array(NSOrderedSet(array: groups)) as? [String] ?? groups
        }

        for (key, value) in original where !managed.contains(key) {
            if key == "aps-environment", !notifications {
                log.append("\(label): dropped aps-environment (notifications off).")
                continue
            }
            guard let granted = profileGrants[key] else {
                if let seen = installBlocklist[key] {
                    log.append("\(label): removed \(key): the profile doesn't grant it and iOS refuses the install with it (seen in \(seen)).")
                } else {
                    log.append("\(label): dropped \(key) (not in the profile).")
                }
                continue
            }
            switch (value, granted) {
            // You can't sign with the wildcard itself. The app wouldn't know what to do with it, or every app would
            // share the same iCloud storage.
            case (let wanted as String, let pattern as String) where pattern.contains("*"):
                if let fit = fitted(wanted, to: pattern, team: team, renamed: renamed) { result[key] = fit }
                else { log.append("\(label): dropped \(key) (\(wanted) isn't covered by the profile's \(pattern)).") }
            case (let wanted as [String], let pattern as String) where pattern.contains("*"):
                let kept = wanted.compactMap { fitted($0, to: pattern, team: team, renamed: renamed) }
                if kept.isEmpty { log.append("\(label): dropped \(key) (values not in the profile).") } else { result[key] = kept }
            case (_, let grantedValue as String):
                result[key] = grantedValue                       // e.g. aps-environment: the profile decides
            case (let wanted as [String], let grantedValues as [String]):
                let kept = wanted.filter { item in grantedValues.contains { Entitlements.matches(pattern: $0, value: item) } }
                if kept.isEmpty { log.append("\(label): dropped \(key) (values not in the profile).") } else { result[key] = kept }
            case (let wanted as Bool, let grantedFlag as Bool):
                if grantedFlag || !wanted { result[key] = wanted } else { log.append("\(label): dropped \(key) (profile says false).") }
            case (_, let grantedValues as [String]) where grantedValues.contains("*"):
                result[key] = value
            default:
                result[key] = granted
            }
        }
        return result
    }
}
