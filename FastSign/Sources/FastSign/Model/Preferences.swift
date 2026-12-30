import SwiftUI

struct Preferences: Codable, Sendable {
    var hasInstalledOnce = false             // explain "fastsign.dev" in Apple's prompt the first time
    var skippedCertificate = false
    var appearance: Appearance = .dark
    var options: [String: SignOptions] = [:] // remembered per bundle ID it installs as
    var installStyle: InstallStyle = .fullColour   // Library > Appearance > Install screen
    var heroStyle: HeroStyle = .stack               // the app page hero's icon treatment
    var accent: Accent = .lime                      // the colour Theme.lime stands for: Get, progress, ticks
    var startPage: DiscoverSide = .fastSign         // the half Discover opens on, and the word named first
    var showsApps = true                            // every app on the Library page, or one line that opens them
    var hiddenUpdates: Set<String> = []             // bundle IDs of apps to leave at the version they are

    enum InstallStyle: String, Codable, CaseIterable, Sendable {
        case fullColour, ring
        var title: String {
            switch self { case .fullColour: "Full colour"; case .ring: "Ring" }
        }
    }

    enum HeroStyle: String, Codable, CaseIterable, Sendable {
        case stack, flat, glow, reflection, compact
        var title: String {
            switch self {
            case .stack: "3D stack"
            case .flat: "Flat"
            case .glow: "Glow"
            case .reflection: "Reflection"
            case .compact: "Compact"
            }
        }
    }

    enum Accent: String, Codable, CaseIterable, Sendable {
        case lime, mint, sky, lilac, pink, peach
        var title: String {
            switch self {
            case .lime: "Lime"
            case .mint: "Mint"
            case .sky: "Sky"
            case .lilac: "Lilac"
            case .pink: "Pink"
            case .peach: "Peach"
            }
        }
    }

    init() {}

    /// Everything's optional, so adding a setting never resets the others.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasInstalledOnce = try container.decodeIfPresent(Bool.self, forKey: .hasInstalledOnce) ?? false
        skippedCertificate = try container.decodeIfPresent(Bool.self, forKey: .skippedCertificate) ?? false
        appearance = (try? container.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? .dark
        options = (try? container.decodeIfPresent([String: SignOptions].self, forKey: .options)) ?? [:]
        installStyle = (try? container.decodeIfPresent(InstallStyle.self, forKey: .installStyle)) ?? .fullColour
        heroStyle = (try? container.decodeIfPresent(HeroStyle.self, forKey: .heroStyle)) ?? .stack
        accent = (try? container.decodeIfPresent(Accent.self, forKey: .accent)) ?? .lime
        showsApps = (try? container.decodeIfPresent(Bool.self, forKey: .showsApps)) ?? true
        hiddenUpdates = (try? container.decodeIfPresent(Set<String>.self, forKey: .hiddenUpdates)) ?? []
        startPage = (try? container.decodeIfPresent(DiscoverSide.self, forKey: .startPage)) ?? .fastSign
    }

    enum Appearance: String, Codable, CaseIterable, Sendable {
        case dark, light, system
        var title: String {
            switch self { case .dark: "Dark"; case .light: "Light"; case .system: "Match iPhone" }
        }
        var scheme: ColorScheme? {
            switch self { case .dark: .dark; case .light: .light; case .system: nil }
        }
    }
}
