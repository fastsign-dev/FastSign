import Foundation
import ObjectiveC

/// Private APIs to see what's installed. If Apple removes or renames one we get nil, not a crash.
enum Workspace {
    private static func workspace() -> NSObject? {
        guard let cls: AnyObject = NSClassFromString("LSApplicationWorkspace") else { return nil }
        let sel = NSSelectorFromString("defaultWorkspace")
        guard cls.responds(to: sel) else { return nil }
        return cls.perform(sel)?.takeUnretainedValue() as? NSObject
    }

    /// Only calls it if it still returns what we expect.
    private static func implementation(_ target: NSObject, _ name: String,
                                       returning returnTypes: Set<String>) -> (Selector, IMP)? {
        let sel = NSSelectorFromString(name)
        guard target.responds(to: sel), let method = class_getInstanceMethod(type(of: target), sel),
              let encoding = method_copyReturnType(method) as UnsafeMutablePointer<CChar>? else { return nil }
        defer { free(encoding) }
        guard returnTypes.contains(String(cString: encoding)) else { return nil }
        return (sel, method_getImplementation(method))
    }

    private static func callBool(_ target: NSObject, _ name: String, _ arg: NSString) -> Bool? {
        guard let (sel, imp) = implementation(target, name, returning: ["B", "c"]) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, NSString) -> Bool
        return unsafeBitCast(imp, to: Fn.self)(target, sel, arg)
    }

    private static func proxy(_ bundleID: String) -> NSObject? {
        guard let cls: AnyObject = NSClassFromString("LSApplicationProxy") else { return nil }
        let sel = NSSelectorFromString("applicationProxyForIdentifier:")
        guard cls.responds(to: sel) else { return nil }
        return cls.perform(sel, with: bundleID)?.takeUnretainedValue() as? NSObject
    }

    private static func value(_ obj: NSObject, _ key: String) -> Any? {
        guard obj.responds(to: NSSelectorFromString(key)) else { return nil }
        return obj.value(forKey: key)
    }

    /// Whether the private API exists at all on this iOS.
    static var available: Bool { workspace() != nil && NSClassFromString("LSApplicationProxy") != nil }

    struct Installed: Sendable {
        var version: String?
        var shortVersion: String?
        var teamID: String?
        var isPlaceholder: Bool
    }

    /// nil when not installed or unknown.
    static func installed(_ bundleID: String) -> Installed? {
        if let ws = workspace(), let ok = callBool(ws, "applicationIsInstalled:", bundleID as NSString), !ok { return nil }
        guard let appProxy = proxy(bundleID) else { return nil }
        if let installed = value(appProxy, "isInstalled") as? Bool, !installed { return nil }
        return Installed(
            version: value(appProxy, "bundleVersion") as? String,
            shortVersion: value(appProxy, "shortVersionString") as? String,
            // Can be "None", and then every app looks like someone else's.
            teamID: (value(appProxy, "teamID") as? String).flatMap { $0.utf8.count == 10 ? $0 : nil },
            isPlaceholder: (value(appProxy, "isPlaceholder") as? Bool) ?? false
        )
    }

    static func isInstalled(_ bundleID: String) -> Bool {
        if let ws = workspace(), let ok = callBool(ws, "applicationIsInstalled:", bundleID as NSString) { return ok }
        return installed(bundleID) != nil
    }

    /// Fraction 0...1 of iOS's install progress, nil when there is none.
    static func installProgress(_ bundleID: String) -> Double? {
        guard let ws = workspace(),
              let (sel, imp) = implementation(ws, "installProgressForBundleID:makeSynchronous:", returning: ["@"])
        else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, NSString, Bool) -> Unmanaged<AnyObject>?
        let progress = unsafeBitCast(imp, to: Fn.self)(ws, sel, bundleID as NSString, true)
        return (progress?.takeUnretainedValue() as? Progress)?.fractionCompleted
    }

    static func open(_ bundleID: String) -> Bool {
        guard let ws = workspace() else { return false }
        return callBool(ws, "openApplicationWithBundleID:", bundleID as NSString) ?? false
    }
}
