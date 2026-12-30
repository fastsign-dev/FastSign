import Foundation

/// The question about NexRevokeDNS Dynamic, on screen.
struct DNSQuestion: Equatable {
    var uid = ""
}

/// Offering it: only in copies whose setup.json says so. Everyone else never sees any of this.
extension AppModel {
    var offersDNS: Bool { UserDefaults.standard.bool(forKey: NexRevokeDNS.offeredKey) }

    /// Once, when nothing else is up. Leaving to get a UID isn't an answer, so it's asked again on coming back.
    func offerDNS() {
        #if DEBUG
        guard UserDefaults.standard.string(forKey: "FSLens") == nil else { return }
        #endif
        guard offersDNS, !UserDefaults.standard.bool(forKey: NexRevokeDNS.askedKey),
              !showOnboarding, !earlyAccessDue, nothingUp else { return }
        dnsQuestion = DNSQuestion()
    }

    /// Once whatever was up has gone.
    func offerDNSSoon() {
        guard offersDNS else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            offerDNS()
        }
    }

    /// `fastsign://nexrevokedns?uid=`. Asks with the UID filled in: a link never turns anything on by itself.
    func askAboutDNS(uid: String) {
        guard offersDNS else { return }
        let uid = NexRevokeDNS.uid(uid) ?? ""
        guard showSettings else { dnsQuestion = DNSQuestion(uid: uid); return }
        // An alert can't open over Settings.
        showSettings = false
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            dnsQuestion = DNSQuestion(uid: uid)
        }
    }

    /// nil: not now.
    func answerDNS(uid: String?) {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: NexRevokeDNS.askedKey)
        guard let uid = uid.flatMap(NexRevokeDNS.uid) else { return }
        defaults.set(uid, forKey: NexRevokeDNS.uidKey)
        defaults.set(true, forKey: NexRevokeDNS.onKey)
    }
}
