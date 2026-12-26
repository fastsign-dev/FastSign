import Foundation

/// Works out how much space an install needs, just from the zip's list of files. "Twice the IPA" isn't good enough,
/// some apps need a lot more than that.
///
/// - I: the IPA.
/// - U: the unpacked app. Every file takes up at least 4 KB, and that adds up when there are tens of thousands.
/// - Z: the signed app as a zip.
/// - L: the biggest executable, because zsign writes the new one next to it.
/// - D: iOS's own copy. Same size as U.
struct SpacePlan: Equatable, Sendable {
    var ipa: Int64
    var unpacked: Int64
    var zipped: Int64
    var largestMachO: Int64
    /// Imported files stay after unzipping, downloads get deleted.
    var keepsIPA: Bool
    /// The signed folder is served as a zip built on the fly, so there is no zip on disk.
    var virtualZip: Bool = VirtualZip.enabled
    /// Faster signing never unpacks anything: the IPA stays, and iOS's copy goes next to it.
    var streamed = false

    static let fixedHeadroom: Int64 = 50 << 20
    static let block: Int64 = 4096

    var installd: Int64 { unpacked }
    /// 1% and 50 MB extra, and room for zsign's temporary copy. That covers ElleKit too.
    var headroom: Int64 { (streamed ? 0 : largestMachO) + unpacked / 100 + Self.fixedHeadroom }

    /// Bytes on disk at each stage, before headroom.
    var stages: [(name: String, bytes: Int64)] {
        if streamed { return [("install", ipa + installd)] }
        let kept = keepsIPA ? ipa : 0
        if virtualZip {
            return [("unzip", ipa + unpacked), ("sign", kept + unpacked), ("install", kept + unpacked + installd)]
        }
        return [("unzip", ipa + unpacked), ("sign", kept + unpacked), ("package", kept + unpacked + zipped),
                ("install", kept + zipped + installd)]
    }

    /// The most the job has on disk at once, headroom included.
    var peak: Int64 { (stages.map(\.bytes).max() ?? 0) + headroom }

    /// How much has to be free now, if `onDisk` of it is already there.
    func needFree(onDisk: Int64 = 0) -> Int64 { max(0, peak - onDisk) }

    /// How much has to be free before zipping. With a real zip that's its size. Once the folder's gone, iOS's copy fits
    /// in there. Without one, it's iOS's copy next to the folder.
    var needBeforePackaging: Int64 { (virtualZip ? installd : zipped) + headroom }

    /// Reads it from the IPA. If a file is in there twice, the last one counts, same as when unzipping.
    static func measure(ipa url: URL, keepsIPA: Bool) throws -> SpacePlan {
        let zip = try ZipReader(url: url)
        let ipaBytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var sizes: [String: ZipReader.Entry] = [:]
        var dirs = Set<Substring>()
        var headers: Int64 = 0
        var seal: Int64 = 0
        for entry in zip.entries where entry.name.hasPrefix("Payload/") {
            // Folders take up space too, even if the zip doesn't list them.
            var parent = Substring(entry.name)
            while let slash = parent.lastIndex(of: "/") {
                parent = parent[..<slash]
                if !dirs.insert(parent).inserted { break }
            }
            if entry.isDirectory { continue }
            let nameLength = Int64(entry.name.utf8.count)
            let zip64 = entry.size >= 0xFFFF_FFFF || entry.localHeaderOffset >= 0xFFFF_FFFF
            headers += 30 + 46 + 2 * nameLength + (zip64 ? 48 : 0)
            // What a file adds to the seal. Around 280 bytes each, for an app with 70,000 of them.
            seal += 2 * nameLength + 240
            sizes[entry.name] = entry
        }
        for dir in dirs { headers += 30 + 46 + 2 * Int64(dir.utf8.count + 1) }
        headers += 22 + 56 + 20  // end of central directory, zip64 record and locator
        let files = sizes.values.sorted { $0.size > $1.size }
        let bytes = files.reduce(Int64(0)) { $0 + Int64(clamping: $1.size) } + seal
        let blocks = files.reduce(Int64(0)) { $0 + roundUp(Int64(clamping: $1.size)) } + Int64(dirs.count) * block + roundUp(seal)
        // Finds the biggest executable by looking at the biggest files first. After 64 misses we just assume the next
        // one is it. If we can't read a file, treat it as code.
        var largest: Int64 = 0
        for (i, entry) in files.enumerated() {
            guard i < 64, let head = try? zip.read(entry, limit: 4), !isMachOMagic(head) else {
                largest = Int64(clamping: entry.size)
                break
            }
        }
        return SpacePlan(ipa: ipaBytes, unpacked: blocks, zipped: bytes + headers, largestMachO: largest, keepsIPA: keepsIPA)
    }

    /// For when we only know one size. The most I've seen is 3.13 times the IPA, so go with 3.2.
    /// `streamed` if faster signing gets the first try. Should it pass, the classic way measures again for itself.
    static func estimate(ipaBytes: Int64?, unpackedBytes: Int64?, keepsIPA: Bool, streamed: Bool = false) -> SpacePlan? {
        guard let ipa = ipaBytes ?? unpackedBytes, let unpacked = unpackedBytes ?? ipaBytes.map({ $0 * 32 / 10 }),
              ipa > 0, unpacked > 0 else { return nil }
        return SpacePlan(ipa: ipa, unpacked: unpacked, zipped: unpacked + unpacked / 100, largestMachO: unpacked / 4,
                         keepsIPA: keepsIPA, streamed: streamed)
    }

    static func roundUp(_ n: Int64) -> Int64 { (n + block - 1) / block * block }

    static func isMachOMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magic = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return [0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE, 0xCAFEBABE, 0xCAFEBABF, 0xBEBAFECA, 0xBFBAFECA].contains(magic)
    }

    static func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// "This app needs about 2.1 GB free to sign and install. 1.2 GB is free: free up 900 MB more."
    func shortfallMessage(free: Int64, onDisk: Int64 = 0) -> String {
        let need = needFree(onDisk: onDisk)
        return "This app needs about \(Self.format(need)) free to sign and install. \(Self.format(free)) is free: free up \(Self.format(need - free)) more."
    }
}
