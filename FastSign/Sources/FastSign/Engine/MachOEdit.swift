import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Changes what an app loads, for the tweak fixes.
///
/// Only reads and writes the headers, so a 200 MB file is no problem. There's a bit of empty space after the headers,
/// and we only grow into that, and only if it's really empty. We also leave 16 bytes for zsign, which has to add one
/// more command. If it doesn't fit, it throws.
enum MachOEdit {
    struct Failure: Error, CustomStringConvertible {
        var reason: String
        var description: String { reason }
    }

    static let LC_SEGMENT: UInt32 = 0x1, LC_SEGMENT_64: UInt32 = 0x19
    static let LC_LOAD_DYLIB: UInt32 = 0xC, LC_ID_DYLIB: UInt32 = 0xD
    static let LC_LOAD_WEAK_DYLIB: UInt32 = 0x8000_0018, LC_REEXPORT_DYLIB: UInt32 = 0x8000_001F
    static let LC_LAZY_LOAD_DYLIB: UInt32 = 0x20, LC_LOAD_UPWARD_DYLIB: UInt32 = 0x8000_0023
    static let LC_RPATH: UInt32 = 0x8000_001C, LC_CODE_SIGNATURE: UInt32 = 0x1D
    static let LC_BUILD_VERSION: UInt32 = 0x32, LC_VERSION_MIN_MACOSX: UInt32 = 0x24
    static let loadCommands: Set<UInt32> = [LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB]
    static let CPU_TYPE_ARM64: UInt32 = 0x0100_000C
    static let CPU_SUBTYPE_ARM64E: UInt32 = 2
    static let CPU_SUBTYPE_PTRAUTH_ABI: UInt32 = 0x8000_0000
    static let MH_EXECUTE: UInt32 = 2, MH_DYLIB: UInt32 = 6, MH_BUNDLE: UInt32 = 8

    struct Command {
        var cmd: UInt32
        var bytes: [UInt8]
        /// The string a dylib or rpath command carries.
        var string: String? {
            guard MachOEdit.loadCommands.contains(cmd) || cmd == MachOEdit.LC_ID_DYLIB || cmd == MachOEdit.LC_RPATH,
                  bytes.count >= 12 else { return nil }
            let at = Int(MachOEdit.u32(bytes, 8))
            guard at < bytes.count else { return nil }
            let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[at..<end], as: UTF8.self)
        }
        var isWeak: Bool { cmd == MachOEdit.LC_LOAD_WEAK_DYLIB }
        var isLoad: Bool { MachOEdit.loadCommands.contains(cmd) }
    }

    struct Slice {
        var offset: Int              // in the file
        var size: Int
        var is64: Bool
        var cputype: UInt32
        var cpusubtype: UInt32
        var filetype: UInt32
        var commands: [Command]
        var tableEnd: Int            // header + sizeofcmds, relative to the slice
        var limit: Int               // end of the zeroed free space, relative to the slice
        var dirty = false
        var dirtyEnd = 0             // bytes from the slice start that must be written back
        var headerSize: Int { is64 ? 32 : 28 }
        var hasSignature: Bool { commands.contains { $0.cmd == MachOEdit.LC_CODE_SIGNATURE } }
        var loads: [(name: String, weak: Bool)] {
            commands.filter(\.isLoad).compactMap { command in command.string.map { ($0, command.isWeak) } }
        }
        var rpaths: [String] { commands.filter { $0.cmd == MachOEdit.LC_RPATH }.compactMap(\.string) }
        var installName: String? { commands.first { $0.cmd == MachOEdit.LC_ID_DYLIB }?.string }
        var isArm64: Bool { cputype == MachOEdit.CPU_TYPE_ARM64 }
        var isArm64e: Bool { isArm64 && (cpusubtype & 0xFF) == MachOEdit.CPU_SUBTYPE_ARM64E }
        /// Built for iOS, not for a Mac or the simulator. Old files don't say, or only which iOS.
        var isForPhones: Bool {
            guard let build = commands.first(where: { $0.cmd == MachOEdit.LC_BUILD_VERSION }), build.bytes.count >= 12 else {
                return !commands.contains { $0.cmd == MachOEdit.LC_VERSION_MIN_MACOSX }
            }
            return MachOEdit.u32(build.bytes, 8) == 2
        }
        /// Free bytes after the table, less the code-signature reserve.
        var free: Int { limit - tableEnd - (hasSignature ? 0 : 16) }
    }

    struct FatArch { var cputype: UInt32; var cpusubtype: UInt32; var offset: Int; var size: Int }

    struct File {
        var fat: [FatArch]           // empty for a thin file
        var fatDirty = false
        var slices: [Slice]
        var dirty: Bool { fatDirty || slices.contains(where: \.dirty) }
        /// What a third-party process loads: the arm64 slice, else the first.
        var primary: Slice? { slices.first { $0.isArm64 && !$0.isArm64e } ?? slices.first }
    }

    static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
    static func u32be(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }
    static func u64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(u32(b, at)) | UInt64(u32(b, at + 4)) << 32 }
    static func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
    static func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// Reads `count` bytes at `offset`, nil when short.
    private static func read(_ handle: FileHandle, _ offset: Int, _ count: Int) -> [UInt8]? {
        guard count >= 0 else { return nil }
        if count == 0 { return [] }
        let fd = handle.fileDescriptor
        var short = false
        let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let got = pread(fd, buffer.baseAddress! + filled, count - filled, off_t(offset + filled))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { short = true; return }
                filled += got
            }
        }
        return short ? nil : bytes
    }

    /// A link's own size, not its target's; 0 when it can't be read.
    static func fileSize(_ url: URL) -> Int {
        var st = stat()
        return lstat(url.path, &st) == 0 ? Int(st.st_size) : 0
    }

    /// Whether the file starts with a Mach-O or fat magic (cheap, 4 bytes).
    static func looksLikeMachO(_ url: URL) -> Bool {
        let head = FileTree.head(url.path, 4)
        guard head.count == 4 else { return false }
        let magic = u32(head, 0)
        return magic == 0xFEED_FACF || magic == 0xFEED_FACE || u32be(head, 0) == 0xCAFE_BABE
    }

    /// Reads the headers. nil if it isn't code, or something in there doesn't add up.
    static func read(_ url: URL) -> File? {
        let total = fileSize(url)
        guard total >= 28, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = read(handle, 0, 8) else { return nil }
        if u32be(head, 0) == 0xCAFE_BABE {
            let count = Int(u32be(head, 4))
            guard count >= 1, count <= 32, let table = read(handle, 8, count * 20) else { return nil }
            var fat: [FatArch] = []
            var slices: [Slice] = []
            for i in 0..<count {
                let entry = i * 20
                let offset = Int(u32be(table, entry + 8)), size = Int(u32be(table, entry + 12))
                guard offset >= 8 + count * 20, size >= 28, offset + size <= total,
                      let slice = slice(handle, offset, size) else { return nil }
                fat.append(FatArch(cputype: u32be(table, entry), cpusubtype: u32be(table, entry + 4),
                                   offset: offset, size: size))
                slices.append(slice)
            }
            return File(fat: fat, slices: slices)
        }
        guard let slice = slice(handle, 0, total) else { return nil }
        return File(fat: [], slices: [slice])
    }

    private static func slice(_ handle: FileHandle, _ offset: Int, _ size: Int) -> Slice? {
        guard let header = read(handle, offset, 28) else { return nil }
        let magic = u32(header, 0)
        guard magic == 0xFEED_FACF || magic == 0xFEED_FACE else { return nil }
        let is64 = magic == 0xFEED_FACF
        let headerSize = is64 ? 32 : 28
        let ncmds = Int(u32(header, 16)), sizeofcmds = Int(u32(header, 20))
        guard headerSize + sizeofcmds <= size, ncmds <= 4096, sizeofcmds <= 1 << 20,
              let table = read(handle, offset + headerSize, sizeofcmds) else { return nil }
        var commands: [Command] = []
        var at = 0
        var limit = size
        for _ in 0..<ncmds {
            guard at + 8 <= sizeofcmds else { return nil }
            let cmd = u32(table, at), cmdsize = Int(u32(table, at + 4))
            guard cmdsize >= 8, at + cmdsize <= sizeofcmds else { return nil }
            let body = Array(table[at..<(at + cmdsize)])
            if cmd == LC_SEGMENT_64 || cmd == LC_SEGMENT {
                let wide = cmd == LC_SEGMENT_64
                guard body.count >= (wide ? 72 : 56) else { return nil }
                guard let fileoff = wide ? Int(exactly: u64(body, 40)) : Int(u32(body, 32)),
                      let filesize = wide ? Int(exactly: u64(body, 48)) : Int(u32(body, 36)) else { return nil }
                if fileoff > 0, filesize > 0 { limit = min(limit, fileoff) }
                let nsects = Int(u32(body, wide ? 64 : 48))
                let firstSection = wide ? 72 : 56, sectionSize = wide ? 80 : 68
                let offsetAt = wide ? 48 : 40, flagsAt = wide ? 64 : 56
                for j in 0..<nsects {
                    let section = firstSection + j * sectionSize
                    guard section + sectionSize <= body.count else { return nil }
                    let sectionOffset = Int(u32(body, section + offsetAt))
                    let type = u32(body, section + flagsAt) & 0xFF
                    // These kinds of sections have nothing in the file.
                    if sectionOffset > 0, type != 0x1, type != 0xC, type != 0x12 { limit = min(limit, sectionOffset) }
                }
            }
            commands.append(Command(cmd: cmd, bytes: body))
            at += cmdsize
        }
        let tableEnd = headerSize + sizeofcmds
        guard limit >= tableEnd else { return nil }
        // Only counts as free if it's all zeros. If not, there's something in there we don't know about.
        let gap = min(limit - tableEnd, 64 << 10)
        limit = tableEnd + gap
        if gap > 0 {
            guard let bytes = read(handle, offset + tableEnd, gap) else { return nil }
            if let used = bytes.firstIndex(where: { $0 != 0 }) { limit = tableEnd + used }
        }
        return Slice(offset: offset, size: size, is64: is64, cputype: u32(header, 4), cpusubtype: u32(header, 8),
                     filetype: u32(header, 12), commands: commands, tableEnd: tableEnd, limit: limit)
    }

    /// Makes a load command for `string`. The versions come from `like`.
    static func command(_ cmd: UInt32, string: String, like: Command?, is64: Bool) -> Command {
        let align = is64 ? 8 : 4
        let header = cmd == LC_RPATH ? 12 : 24
        let text = Array(string.utf8) + [0]
        let total = (header + text.count + align - 1) / align * align
        var bytes = [UInt8](repeating: 0, count: total)
        bytes.replaceSubrange(0..<4, with: le(cmd))
        bytes.replaceSubrange(4..<8, with: le(UInt32(total)))
        bytes.replaceSubrange(8..<12, with: le(UInt32(header)))
        if header == 24 {
            if let like, like.bytes.count >= 24 { bytes.replaceSubrange(12..<24, with: like.bytes[12..<24]) }
            else { bytes.replaceSubrange(16..<24, with: le(0x10000) + le(0x10000)) }
        }
        bytes.replaceSubrange(header..<(header + text.count), with: text)
        return Command(cmd: cmd, bytes: bytes)
    }

    /// Swaps the load commands. Throws if they don't fit in front of the code. Leaves 16 bytes for the signature
    /// command if there isn't one yet.
    static func replaceCommands(_ file: inout File, slice index: Int, with commands: [Command]) throws {
        var slice = file.slices[index]
        let size = commands.reduce(0) { $0 + $1.bytes.count }
        let reserve = commands.contains { $0.cmd == LC_CODE_SIGNATURE } ? 0 : 16
        guard slice.headerSize + size + reserve <= slice.limit else {
            let grow = size - (slice.tableEnd - slice.headerSize)
            throw Failure(reason: "its header has no room for the change (needs \(grow) more bytes, has \(max(0, slice.free)))")
        }
        slice.dirtyEnd = max(slice.dirtyEnd, slice.tableEnd, slice.headerSize + size)
        slice.commands = commands
        slice.tableEnd = slice.headerSize + size
        slice.dirty = true
        file.slices[index] = slice
    }

    /// Rewrites one load path in every slice. Returns how many slices changed.
    @discardableResult
    static func rewriteLoad(_ file: inout File, from old: String, to new: String) throws -> Int {
        var changedSlices = 0
        for i in file.slices.indices {
            let slice = file.slices[i]
            var changed = false
            let commands = slice.commands.map { existing -> Command in
                guard existing.isLoad, existing.string == old else { return existing }
                changed = true
                return command(existing.cmd, string: new, like: existing, is64: slice.is64)
            }
            if changed {
                try replaceCommands(&file, slice: i, with: commands)
                changedSlices += 1
            }
        }
        return changedSlices
    }

    /// Sets the install name (LC_ID_DYLIB) in every slice that has one.
    static func setInstallName(_ file: inout File, to new: String) throws {
        for i in file.slices.indices {
            let slice = file.slices[i]
            guard slice.installName != nil, slice.installName != new else { continue }
            let commands = slice.commands.map { existing in
                existing.cmd == LC_ID_DYLIB ? command(existing.cmd, string: new, like: existing, is64: slice.is64) : existing
            }
            try replaceCommands(&file, slice: i, with: commands)
        }
    }

    /// Adds a search path where it's missing, after the last one.
    static func addRpath(_ file: inout File, _ path: String) throws {
        for i in file.slices.indices {
            let slice = file.slices[i]
            guard !slice.rpaths.contains(path) else { continue }
            var commands = slice.commands
            let at = (commands.lastIndex { $0.cmd == LC_RPATH }).map { $0 + 1 } ?? commands.count
            commands.insert(command(LC_RPATH, string: path, like: nil, is64: slice.is64), at: at)
            try replaceCommands(&file, slice: i, with: commands)
        }
    }

    /// Makes the app load one more library, after all the others. The code counts them, so the order has to stay.
    static func addLoad(_ file: inout File, _ path: String, weak: Bool) throws {
        for i in file.slices.indices {
            let slice = file.slices[i]
            guard !slice.loads.contains(where: { $0.name == path }) else { continue }
            let load = command(weak ? LC_LOAD_WEAK_DYLIB : LC_LOAD_DYLIB, string: path, like: nil, is64: slice.is64)
            try replaceCommands(&file, slice: i, with: slice.commands + [load])
        }
    }

    /// LiveContainer and Feather do this too: iOS 26 doesn't load old arm64e code unless this one bit is set. Tells you
    /// if anything changed.
    static func fixLegacyArm64e(_ file: inout File) -> Bool {
        var changed = false
        for i in file.fat.indices where file.fat[i].cputype == CPU_TYPE_ARM64 && file.fat[i].cpusubtype == CPU_SUBTYPE_ARM64E {
            file.fat[i].cpusubtype |= CPU_SUBTYPE_PTRAUTH_ABI
            file.slices[i].cpusubtype |= CPU_SUBTYPE_PTRAUTH_ABI
            file.slices[i].dirty = true
            file.slices[i].dirtyEnd = max(file.slices[i].dirtyEnd, file.slices[i].tableEnd)
            file.fatDirty = true
            changed = true
        }
        return changed
    }

    /// Writes the headers back, and only the ones that changed.
    static func write(_ file: File, to url: URL) throws {
        guard file.dirty else { return }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        if file.fatDirty {
            for (i, arch) in file.fat.enumerated() {
                try handle.seek(toOffset: UInt64(8 + i * 20 + 4))
                try handle.write(contentsOf: Data(be(arch.cpusubtype)))
            }
        }
        for slice in file.slices where slice.dirty {
            // The first six fields. The rest stays the way it was.
            let header = le(slice.is64 ? 0xFEED_FACF : 0xFEED_FACE) + le(slice.cputype) + le(slice.cpusubtype)
                + le(slice.filetype) + le(UInt32(slice.commands.count)) + le(UInt32(slice.tableEnd - slice.headerSize))
            var table = slice.commands.flatMap(\.bytes)
            table += [UInt8](repeating: 0, count: max(0, slice.dirtyEnd - slice.tableEnd))
            try handle.seek(toOffset: UInt64(slice.offset))
            try handle.write(contentsOf: Data(header))
            try handle.seek(toOffset: UInt64(slice.offset + slice.headerSize))
            try handle.write(contentsOf: Data(table))
        }
    }
}
