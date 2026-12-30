import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A DNS profile that blocks Apple's certificate checks, one of which iOS needs to install an app. Its Dynamic kind
/// lets that one through for about three minutes when asked, so FastSign asks around an install.
///
/// Only in copies whose setup.json offers it (PreloadedSetup). Everything here is best effort: an install never fails
/// because this service didn't answer.
enum NexRevokeDNS {
    /// This copy offers it: the question at first launch, the switch in Settings and the link.
    static let offeredKey = "nexRevokeDNS.offered"
    static let askedKey = "nexRevokeDNS.asked"
    static let onKey = "nexRevokeDNS.on"
    static let uidKey = "nexRevokeDNS.uid"

    static let page = URL(string: "https://sideloading.net/dns/")!
    static let server = URL(string: "https://dns.sideloading.net")!
    /// What the profile blocks and an install needs.
    static let checkHost = "ppq.apple.com"

    /// The UID as typed or pasted, nil when it can't be one. It goes into a URL's path, so only what the service hands
    /// out (letters and digits, 12 of them today) gets there.
    static func uid(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...64).contains(text.utf8.count),
              text.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        return text
    }

    /// The UID to ask with, nil when it's off.
    static func active(_ defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: offeredKey), defaults.bool(forKey: onKey) else { return nil }
        return defaults.string(forKey: uidKey).flatMap(uid)
    }

    enum Answer: Equatable, Sendable {
        case allowed
        case refused(Int)
        case unreachable
    }

    /// Asks for the check to be let through. Waits `timeout` at most.
    static func allow(uid: String, server: URL = NexRevokeDNS.server, timeout: TimeInterval = 4) async -> Answer {
        let url = server.appendingPathComponent("dynamic").appendingPathComponent(uid).appendingPathComponent("allowPPQ")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // Apple's prompt waits for this, and a request's own timeout only counts silence, so the limit is ours.
        let reply: (data: Data, status: Int)? = await withCheckedContinuation { done in
            let once = Once(done)
            session.dataTask(with: request) { data, response, _ in
                once.finish((response as? HTTPURLResponse).map { (data ?? Data(), $0.statusCode) })
            }.resume()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
        guard let (data, status) = reply else { return .unreachable }
        // A Wi-Fi sign-in page answers 200 to everything, so the words count too.
        let said = String(decoding: data.prefix(200), as: UTF8.self)
        return (200..<300).contains(status) && said.range(of: "PPQ allowed", options: .caseInsensitive) != nil ? .allowed : .refused(status)
    }

    /// When to ask. The service says four minutes and stops after a little over three; asking again starts it over.
    struct Upkeep: Sendable {
        static let renewAfter: TimeInterval = 120
        static let retryAfter: TimeInterval = 15

        private(set) var allowedAt: Date?
        private var triedAt: Date?
        private var asking = false

        /// Whether to ask now. `force`: even when the last answer still holds, for the longest time from here.
        mutating func begin(force: Bool = false, now: Date = Date()) -> Bool {
            guard !asking else { return false }
            if !force {
                if let allowedAt, now.timeIntervalSince(allowedAt) < Self.renewAfter { return false }
                if let triedAt, now.timeIntervalSince(triedAt) < Self.retryAfter { return false }
            }
            triedAt = now
            asking = true
            return true
        }

        mutating func end(_ answer: Answer) {
            asking = false
            // From when it was asked: the answer may have taken seconds.
            if answer == .allowed { allowedAt = triedAt }
        }
    }

    // MARK: - What this phone sees

    /// Whether `host` is blocked on this phone right now: its DNS answers with nothing but zeros. nil when it didn't
    /// answer in time. A phone that was told "blocked" keeps that answer for a while after the service lets the check
    /// through. Only ask once it has been let through: asking before would make the phone remember "blocked".
    static func blockedHere(_ host: String = checkHost, timeout: TimeInterval = 3) async -> Bool? {
        await withCheckedContinuation { (done: CheckedContinuation<Bool?, Never>) in
            let once = Once(done)
            DispatchQueue.global(qos: .userInitiated).async { once.finish(lookUp(host)) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
    }

    /// Every address is all zeros. nil when there are none.
    static func isBlocked(_ addresses: [[UInt8]]) -> Bool? {
        addresses.isEmpty ? nil : addresses.allSatisfy { $0.allSatisfy { $0 == 0 } }
    }

    private static func lookUp(_ host: String) -> Bool? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0 else { return nil }
        defer { freeaddrinfo(list) }
        var addresses: [[UInt8]] = []
        var next = list
        while let info = next?.pointee {
            if info.ai_family == AF_INET {
                info.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { address in
                    addresses.append(withUnsafeBytes(of: address.pointee.sin_addr) { Array($0) })
                }
            } else if info.ai_family == AF_INET6 {
                info.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { address in
                    addresses.append(withUnsafeBytes(of: address.pointee.sin6_addr) { Array($0) })
                }
            }
            next = info.ai_next
        }
        return isBlocked(addresses)
    }

    /// Whichever comes first, the answer or the time limit.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<Value?, Never>?
        init(_ done: CheckedContinuation<Value?, Never>) { self.done = done }
        func finish(_ value: Value?) {
            lock.lock()
            let waiting = done
            done = nil
            lock.unlock()
            waiting?.resume(returning: value)
        }
    }
}
