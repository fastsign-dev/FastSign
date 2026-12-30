import Foundation

// Letting iOS's install check through a DNS that blocks it (NexRevokeDNS.swift).

func runNexRevokeDNSTests(_ t: TestRun) {
    typealias DNS = NexRevokeDNS
    t.check(DNS.uid(" aB3dE6gH9jK2\n") == "aB3dE6gH9jK2", "dns: a pasted UID is trimmed")
    for bad in ["", "abc", "a/../../x", "abc def ghi", "abcdef?x=1", "abcdéf12", "abcdef%2e", String(repeating: "a", count: 65)] {
        t.check(DNS.uid(bad) == nil, "dns: not a UID: \(bad.prefix(12))")
    }

    let suite = "enginecheck.dns"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defaults.set(true, forKey: DNS.onKey)
    defaults.set("aB3dE6gH9jK2", forKey: DNS.uidKey)
    t.check(DNS.active(defaults) == nil, "dns: never in a copy that doesn't offer it")
    defaults.set(true, forKey: DNS.offeredKey)
    t.check(DNS.active(defaults) == "aB3dE6gH9jK2", "dns: on with a UID")
    defaults.set("nope!", forKey: DNS.uidKey)
    t.check(DNS.active(defaults) == nil, "dns: off without a real UID")
    defaults.set("aB3dE6gH9jK2", forKey: DNS.uidKey)
    defaults.set(false, forKey: DNS.onKey)
    t.check(DNS.active(defaults) == nil, "dns: off when switched off")
    defaults.removePersistentDomain(forName: suite)

    t.check(DNS.isBlocked([[0, 0, 0, 0]]) == true && DNS.isBlocked([[0, 0, 0, 0], Array(repeating: 0, count: 16)]) == true, "dns: zeros are a block")
    t.check(DNS.isBlocked([[17, 1, 1, 1]]) == false && DNS.isBlocked([[0, 0, 0, 0], [17, 1, 1, 1]]) == false, "dns: an address isn't")
    t.check(DNS.isBlocked([]) == nil, "dns: no answer isn't either")

    // Two hours at Apple's prompt and installing, a look every second, against a service that stops after 192 s.
    let start = Date(timeIntervalSince1970: 1_000_000)
    func simulate(seconds: Int, answers: (Int) -> DNS.Answer) -> (asked: Int, closed: Int) {
        var upkeep = DNS.Upkeep(), openUntil = -1, asked = 0, closed = 0
        for second in 0..<seconds {
            if upkeep.begin(now: start + Double(second)) {
                asked += 1
                let answer = answers(second)
                if answer == .allowed { openUntil = second + 192 }
                upkeep.end(answer)
            }
            if second >= openUntil { closed += 1 }
        }
        return (asked, closed)
    }
    let steady = simulate(seconds: 7200) { _ in .allowed }
    t.check(steady.closed == 0 && steady.asked == 60, "dns: stays open through a two hour install, asking every two minutes", "\(steady)")
    let flaky = simulate(seconds: 7200) { $0 % 45 == 0 ? .allowed : .unreachable }
    t.check(flaky.closed == 0 && flaky.asked > 90, "dns: a service that misses every other time still never lapses", "\(flaky)")
    let dead = simulate(seconds: 600) { _ in .unreachable }
    t.check(dead.asked == 40, "dns: a dead one is asked every 15 s, not every second", "\(dead)")

    var upkeep = DNS.Upkeep()
    t.check(upkeep.begin(now: start) && !upkeep.begin(now: start + 500) && !upkeep.begin(force: true, now: start), "dns: one question at a time")
    upkeep.end(.allowed)
    t.check(!upkeep.begin(now: start + 119) && upkeep.begin(force: true, now: start + 20), "dns: asks again for the first opening, early")
    upkeep.end(.unreachable)
    t.check(upkeep.allowedAt == start, "dns: a missed answer doesn't forget the last good one")

    let setup = PreloadedSetup.parse(#"{"version":1,"nexRevokeDNS":true,"accent":"pink"}"#)
    t.check(setup.patch.offersNexRevokeDNS && setup.patch.accent == "pink" && setup.ignored.isEmpty, "setup: offers the DNS")
    t.check(PreloadedSetup.parse(#"{"nexRevokeDNS":false}"#).patch.isEmpty, "setup: false offers nothing")
    for bad in [#"{"nexRevokeDNS":1}"#, #"{"nexRevokeDNS":"true"}"#] {
        t.check(PreloadedSetup.parse(bad).ignored == ["nexRevokeDNS"], "setup: only true counts", bad)
    }
}

/// enginecheck dns URL: the requests themselves, against mock_dns.py.
func runNexRevokeDNSMock(_ link: String) -> Int32 {
    // Only the task touches it until the semaphore says it's done.
    nonisolated(unsafe) let t = TestRun()
    let server = URL(string: link)!, finished = DispatchSemaphore(value: 0)
    Task.detached {
        func ask(_ uid: String, timeout: TimeInterval = 4) async -> (NexRevokeDNS.Answer, Double) {
            let from = Date()
            return (await NexRevokeDNS.allow(uid: uid, server: server, timeout: timeout), Date().timeIntervalSince(from))
        }
        let good = await ask("aB3dE6gH9jK2")
        t.check(good.0 == .allowed, "dns mock: let through", "\(good)")
        let state = (try? await URLSession.shared.data(from: server.appendingPathComponent("state"))).map { String(decoding: $0.0, as: UTF8.self) } ?? ""
        t.check(state.contains("aB3dE6gH9jK2"), "dns mock: under the right UID", state)
        let down = await ask("down00000000"), portal = await ask("portal000000"), drop = await ask("drop00000000"), slow = await ask("slow00000000")
        t.check(down.0 == .refused(503), "dns mock: down", "\(down)")
        t.check(portal.0 == .refused(200), "dns mock: a Wi-Fi sign-in page isn't a yes", "\(portal)")
        t.check(drop.0 == .unreachable && drop.1 < 5, "dns mock: hung up", "\(drop)")
        t.check(slow.0 == .unreachable && slow.1 < 5, "dns mock: slow is given up on after 4 s", "\(slow)")
        let nobody = Date()
        let gone = await NexRevokeDNS.allow(uid: "aB3dE6gH9jK2", server: URL(string: "http://127.0.0.1:9")!)
        t.check(gone == .unreachable && Date().timeIntervalSince(nobody) < 5, "dns mock: nobody there")
        let local = await NexRevokeDNS.blockedHere("localhost"), zeros = await NexRevokeDNS.blockedHere("0.0.0.0")
        t.check(local == false && zeros == true, "dns mock: this machine's own lookups", "\(String(describing: local)) \(String(describing: zeros))")
        finished.signal()
    }
    finished.wait()
    print("\(t.count - t.failures)/\(t.count) DNS checks against the mock passed")
    return t.failures == 0 ? 0 : 1
}
