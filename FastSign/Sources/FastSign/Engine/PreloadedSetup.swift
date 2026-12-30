import Foundation
import CoreFoundation

/// Reads `setup.json`, the settings that came with this copy of FastSign. Read once. Everything's optional, and if it's
/// broken nothing changes and the log says why.
enum PreloadedSetup {
    static let fileName = "setup.json"
    static let supportedVersion = 1

    struct Patch: Equatable, Sendable {
        var appearance: String?
        var installStyle: String?
        var heroStyle: String?
        var accent: String?
        var startPage: String?
        /// This copy offers NexRevokeDNS Dynamic (NexRevokeDNS.swift).
        var offersNexRevokeDNS = false

        var isEmpty: Bool { !offersNexRevokeDNS && appearance == nil && installStyle == nil && heroStyle == nil && accent == nil && startPage == nil }
    }

    struct Result: Equatable, Sendable {
        var patch: Patch
        var ignored: [String]
        var reason: String?
    }

    static func parse(_ text: String) -> Result {
        parse(Data(text.utf8))
    }

    static func parse(_ data: Data) -> Result {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return Result(patch: Patch(), ignored: [], reason: "not valid JSON")
        }
        guard let dictionary = object as? [String: Any] else {
            return Result(patch: Patch(), ignored: [], reason: "not a JSON object")
        }
        if let version = dictionary["version"] {
            guard let number = version as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
                  number.intValue == supportedVersion, number.doubleValue == Double(supportedVersion) else {
                return Result(patch: Patch(), ignored: [], reason: "unsupported version")
            }
        }

        var patch = Patch()
        var ignored: [String] = []
        for key in dictionary.keys.sorted() {
            guard let value = dictionary[key] else { continue }
            switch key {
            case "version":
                continue
            case "appearance":
                if let text = value as? String { patch.appearance = text } else { ignored.append(key) }
            case "installScreen":
                if let text = value as? String { patch.installStyle = text } else { ignored.append(key) }
            case "iconStyle":
                if let text = value as? String { patch.heroStyle = text } else { ignored.append(key) }
            case "accent":
                if let text = value as? String { patch.accent = text } else { ignored.append(key) }
            case "startPage":
                if let text = value as? String { patch.startPage = text } else { ignored.append(key) }
            case "nexRevokeDNS":
                if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() { patch.offersNexRevokeDNS = flag.boolValue } else { ignored.append(key) }
            default:
                ignored.append(key)
            }
        }
        return Result(patch: patch, ignored: ignored, reason: nil)
    }
}
