import Foundation

// Faster signing is on until someone turns it off. Uses real UserDefaults.

func runFasterSigningTests(_ t: TestRun) {
    let suite = "fastsign.faster.tests"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }

    t.check(BurrowSigner.enabled(in: defaults), "faster signing: on for someone who never touched it")
    defaults.set(false, forKey: "dev.fastsign.fasterSigning")
    t.check(BurrowSigner.enabled(in: defaults), "faster signing: on for everyone once, whatever an older FastSign saved")
    defaults.set(false, forKey: BurrowSigner.defaultsKey)
    t.check(!BurrowSigner.enabled(in: defaults), "faster signing: stays off for someone who turned it off")
    defaults.set(true, forKey: BurrowSigner.defaultsKey)
    t.check(BurrowSigner.enabled(in: defaults), "faster signing: on for someone who turned it on")
}
