import Foundation

/// What we keep on disk, and what to do when a file's broken.
///
/// - Imported IPAs live in Imports/<uuid>/ for as long as something needs them. The rest gets deleted at launch and
///   with every new import.
/// - Copying happens one at a time, and tries again if iOS is busy. Two at once used to lose one of them.
/// - If we can't read a settings or library file, we move it out of the way instead of writing over it. From a list we
///   keep everything that still works.
enum LibraryStorage {
    static let importGrace: TimeInterval = 10 * 60

    // MARK: - Imported IPAs

    /// Deletes import folders. Without `olderThan`, everything that isn't in `keeping` goes.
    @discardableResult
    static func pruneImports(_ dir: URL, keeping: Set<String> = [], olderThan age: TimeInterval? = nil,
                             now: Date = Date()) -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        var removed: [String] = []
        for item in items where !keeping.contains(item.lastPathComponent) {
            if let age {
                let made = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                guard now.timeIntervalSince(made) > age else { continue }
            }
            if (try? fm.removeItem(at: item)) != nil { removed.append(item.lastPathComponent) }
        }
        return removed.sorted()
    }

    /// How much the files in these folders take up.
    static func size(of folders: [URL]) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var total: Int64 = 0
        for folder in folders {
            for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) ?? .init() {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: - Serial import queue

    private static let importQueue = DispatchQueue(label: "dev.fastsign.imports", qos: .userInitiated)

    /// POSIX errors worth another try: the provider was busy, not the file bad.
    static func isTransient(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain, [EAGAIN, EBUSY, EINTR, ETXTBSY].contains(Int32(current.code)) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Runs `copy` one at a time, up to `attempts` times. Cleans up `dest` before trying again.
    static func copyIn(to dest: URL, attempts: Int = 3, backoff: TimeInterval = 0.25,
                       _ copy: @escaping @Sendable (URL) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            importQueue.async {
                var last: Error?
                for attempt in 1...max(1, attempts) {
                    do {
                        try copy(dest)
                        continuation.resume()
                        return
                    } catch {
                        last = error
                        try? FileManager.default.removeItem(at: dest)
                        guard isTransient(error), attempt < attempts else { break }
                        Thread.sleep(forTimeInterval: backoff * Double(attempt))
                    }
                }
                continuation.resume(throwing: last ?? CocoaError(.fileWriteUnknown))
            }
        }
    }

    // MARK: - Settings and records

    /// Everything in a list that we can still read. `dropped` is how many we can't. nil if it isn't a list.
    static func decodeList<T: Decodable>(_ type: T.Type, from data: Data) -> (items: [T], dropped: Int)? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        let decoder = JSONDecoder()
        var items: [T] = []
        for element in raw {
            guard let data = try? JSONSerialization.data(withJSONObject: element, options: [.fragmentsAllowed]),
                  let item = try? decoder.decode(T.self, from: data) else { continue }
            items.append(item)
        }
        return (items, raw.count - items.count)
    }

    /// Renames a file we can't read to "<name>.unreadable", so we don't save over it. `keepOriginal` makes a copy
    /// instead, for when some of it was fine.
    @discardableResult
    static func quarantine(_ url: URL, keepOriginal: Bool = false) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let aside = url.appendingPathExtension("unreadable")
        try? fm.removeItem(at: aside)
        let ok = keepOriginal ? (try? fm.copyItem(at: url, to: aside)) != nil : (try? fm.moveItem(at: url, to: aside)) != nil
        return ok ? aside : nil
    }
}
