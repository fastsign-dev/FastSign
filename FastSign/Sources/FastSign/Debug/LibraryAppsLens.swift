#if DEBUG
import Foundation

/// DEBUG lenses for Library's apps, on top of `-FSLens library-*`
/// (fake certificates and library, in memory only; nothing installs, opens or reaches the engine):
///   library-apps-8      8 apps, all signed by the active Alex Morgan Ad hoc, nothing to do
///   library-apps-needs  one update keeping data, one update from another team (Brightline), one app on the
///                       revoked Alex Morgan (same team: plain Reinstall), one on the ended Kestrel Apps
///                       development pass (another team: Reinstall needs a delete first), one on Kestrel Apps
///                       ending in 6 days; the rest in two grid groups
///   library-apps-40     32 on the active pass (two same-named YouTube copies), 6 Brightline, 2 revoked
///   library-apps-empty  the certificates, no apps
///   library-apps-fan    8 apps (5 active, 2 Brightline, 1 revoked), the fan opened: cards count their apps
/// Certificates are the fan lens's five (FanLens.swift), plus Kestrel Apps Ad hoc ending in 6 days for `needs`.
extension AppModel {
    func openLibraryAppsLens(_ state: String) {
        var certs = Self.fanLensCertificates("fan-5")
        func find(_ id: String) -> Certificate { certs.first { $0.id == "lens-fan-" + id }! }
        if state == "apps-needs" {
            certs.insert(LensFixture.certificate(id: "lens-fan-ending", holder: "Kestrel Apps", team: "K3S7T2R9LA",
                                                 kind: .adHoc, days: 6), at: 0)
        }
        let main = find("adhoc"), bright = find("bright"), revoked = find("rev")

        let need = state == "apps-40" ? 40 : state == "apps-needs" ? 11 : 10
        let groups = lensGroups(need)
        // Clamped, so a thin catalogue (offline) gives a smaller lens instead of a crash.
        func pick(_ list: [AppGroup], _ range: Range<Int>) -> ArraySlice<AppGroup> {
            list[min(range.lowerBound, list.count)..<min(range.upperBound, list.count)]
        }
        var apps: [InstalledApp] = []
        var day = 0
        /// An older build that has an update. The newest one is often some one-off tweak with nothing
        /// before it, so take any that works.
        func olderOnLine(_ group: AppGroup) -> CatalogueBuild? {
            group.builds.first { group.update(from: $0.version, variant: group.variant(of: $0)) != nil }
        }
        func add(_ group: AppGroup, _ signer: Certificate, older: Bool = false, copyOf: Bool = false) {
            let newest = group.newest
            let build = older ? olderOnLine(group) ?? newest : newest
            if copyOf {
                // A second copy from a file: same name, older version, its own bundle ID.
                let version = group.builds.first { VersionOrder.newer(newest.version, than: $0.version) }?.version ?? "1.0"
                apps.append(lensApp(group, build: build, signer: signer, daysAgo: day, installedID: group.id + ".copy",
                                    originalID: build.bundleID + ".lens", version: version, secondCopy: true))
            } else {
                apps.append(lensApp(group, build: build, signer: signer, daysAgo: day))
            }
            day += 1
        }

        switch state {
        case "apps-8":
            groups.prefix(8).forEach { add($0, main) }
        case "apps-needs":
            let withOlder = groups.filter { olderOnLine($0) != nil }
            let updates = Array(withOlder.prefix(2))
            let rest = groups.filter { g in !updates.contains { $0.id == g.id } }
            if let first = updates.first { add(first, main, older: true) }
            if updates.count > 1 { add(updates[1], bright, older: true) }
            pick(rest, 0..<1).forEach { add($0, revoked) }
            pick(rest, 1..<2).forEach { add($0, find("ended")) }
            pick(rest, 2..<3).forEach { add($0, find("ending")) }
            pick(rest, 3..<7).forEach { add($0, main) }
            pick(rest, 7..<9).forEach { add($0, bright) }
        case "apps-40":
            groups.prefix(31).forEach { add($0, main) }
            if let youTube = groups.first(where: { $0.id == "com.google.ios.youtube" }) ?? groups.first {
                add(youTube, main, copyOf: true)
            }
            pick(groups, 31..<37).forEach { add($0, bright) }
            pick(groups, 37..<39).forEach { add($0, revoked) }
        case "apps-fan":
            groups.prefix(5).forEach { add($0, main) }
            pick(groups, 5..<7).forEach { add($0, bright) }
            pick(groups, 7..<8).forEach { add($0, revoked) }
        default:
            break   // apps-empty
        }
        applyLibraryFixture(certificates: certs, active: main, library: apps)
        installedBundles = Set(apps.map(\.installedBundleID))
    }

    /// Real catalogue apps with clean names and Apple's artwork, the familiar ones first.
    func lensGroups(_ count: Int) -> [AppGroup] {
        let wanted = ["com.spotify.client", "com.google.ios.youtube", "ph.telegra.Telegraph", "com.reddit.Reddit",
                      "com.burbn.instagram", "net.whatsapp.WhatsApp", "com.zhiliaoapp.musically", "com.atebits.Tweetie2",
                      "com.toyopagroup.picaboo", "com.facebook.Facebook", "com.hammerandchisel.discord"]
        var groups = wanted.compactMap { catalogue.group(for: $0) }
        // Trending apps may use any artwork; the fill-up needs Apple's.
        func clean(_ group: AppGroup) -> Bool {
            group.name.count <= 16 && !group.name.contains { "()[]-".contains($0) } && group.iconURL != nil
        }
        for item in catalogue.trending where groups.count < count {
            guard let id = item.build?.bundleID, let group = catalogue.group(for: id), clean(group),
                  !groups.contains(where: { $0.id == group.id }) else { continue }
            groups.append(group)
        }
        if groups.count < count {
            let extra = catalogue.groups.values.sorted { $0.builds.count > $1.builds.count }
                .filter { group in group.isLensFriendly && !groups.contains { $0.id == group.id } }
            groups += extra.prefix(count - groups.count)
        }
        return Array(groups.prefix(count))
    }
}
#endif
