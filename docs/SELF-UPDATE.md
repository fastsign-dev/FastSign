# Updating FastSign itself

A new build of FastSign is just another IPA, installed over the old one. Whether the user keeps their certificates,
Library and settings comes down to one rule. FastSign can also do this itself: it signs a newer FastSign with the
user's certificate and installs it over the running copy. The full loop (offer, sign, hand-off, relaunch, certificates
still usable) has been run on an iOS 27 iPhone.

## The rule

The new build must have **the same bundle ID and the same team** as the copy on the iPhone.

- Same bundle ID and team: iOS treats it as an update. The app container (Application Support, UserDefaults) and the
  Keychain items stay. Certificates, the Library, remembered options and the install ledger all survive.
- Different team, same bundle ID: iOS refuses the install ("Unable to Install", the MismatchedApplicationIdentifier
  case). The user has to delete FastSign first, which deletes everything above. Their certificate files are gone
  unless they kept the originals.
- Different bundle ID: iOS installs it as a second app with an empty container. The old copy keeps working, with all its
  data, until it's deleted.
- Same team, but a different application-identifier (an explicit App ID profile for another ID): installd refuses the
  upgrade too.

## Where the data lives

| What | Where | Survives an update | Survives a delete |
|---|---|---|---|
| Certificates (p12, profile) | Application Support/FastSign/Certificates | Yes | No |
| Certificate passwords | Keychain, service per certificate | Yes | Usually not; don't rely on it |
| Library, options, ledger | UserDefaults and Documents | Yes | No |
| Self-update record | Application Support/FastSign/self-update.json | Read once at the next launch | No |

## FastSign updating itself

iOS 26 and later only. Before that, iOS closes FastSign as it starts updating it, which stops the server the update
comes from, and the install ends in "Unable to Install" (seen on iOS 18.6). There (`SelfUpdate.updatesItself`), Update
becomes Open Website, with the steps for app.fastsign.dev's Install from browser, and Beta updates is hidden because the
website only has Stable.

### The flow

1. **Offer.** Settings shows "Update FastSign" only when an update source is configured (below). The row shows the
   offered version in Mono, "Up to date", or one plain line when the source can't be read.
2. **Checks before anything happens** (`LiveEngine.selfUpdateReadiness`):
   - Certificate: the one FastSign is signed with, if it's one of the user's (its leaf is in FastSign's embedded
     profile; the profile UUID breaks a tie), and usable. Else the active certificate.
   - Team: if that certificate's team isn't FastSign's, an alert says iOS will refuse it and what deleting FastSign
     would cost. Nothing is installed.
   - application-identifier: the running one while the certificate covers it, compared as text. Feather signs with the
     profile's own (`TEAM.com.*`, `TEAM.*`), and the update has to match that. Otherwise wildcard profiles give
     `TEAM.<running bundle ID>` (or an ID inside a narrower wildcard such as `TEAM.com.*` that doesn't cover it), and
     an explicit one its own. If that isn't the running one, installd would refuse it, so it's explained the same way.
3. **The normal install screen**, titled FastSign, subtitle "Update to 1.2 (7)", with the line "FastSign will close
   to finish the update." Download (sha256 checked when the source gives one), sign, verify, Apple's prompt.
4. **Signing** (`SignPipeline` with `SelfUpdate.Target`):
   - Refused unless the IPA is FastSign (executable `FastSign` plus the `fastsign` scheme or the check queries) and
     newer than the running build (marketing version, then build number). Never a downgrade, except the exact version
     Return to Stable named (`Target.returningTo`), or a FastSign IPA the user opened (`Target.anyVersion`).
   - Options are forced: the running bundle ID (`Bundle.main`), URL schemes kept, nothing customised.
   - Info.plist (`SelfUpdate.rewriteInfo`, inside `InfoPlistEditor.apply`): `CFBundleIdentifier` is the running one;
     `BGTaskSchedulerPermittedIdentifiers` start with it whatever prefix the IPA came with; any
     check-scheme URL entry is removed (FastSign must never answer its own fsckNN); `fastsign://` is there;
     `LSApplicationQueriesSchemes` has fsck00 to fsck19.
   - Entitlements (`SelfUpdate.pinEntitlements`): the running build's signed `keychain-access-groups` first and in
     order (the first is the default Keychain group) and its App Groups, where the profile allows them. What can't be
     kept is logged. FastSign has no App Groups today.
   - No check scheme and no App Group ledger entry for FastSign.
5. **Serve and hand off** (`InstallRun`): a pending record is saved before Apple's prompt opens. The InstallWatch
   timeout isn't used for FastSign itself. When FastSign's local server has sent every byte, FastSign hands off
   (below). The old process never reports Done.
6. **Next launch** (`SelfUpdateModel.readPendingAtLaunch`): the record is read and cleared. Running the record's new
   version: "FastSign updated. Now on 1.2 (7). Your certificates and apps are still here." Still the old version:
   "FastSign wasn't updated. It's still on 1.0 (1). Try again from Settings." with Copy Log. After Return to Stable:
   "You're back on Stable". The first update to a build with the early access note shows that instead of the success
   notice. Anything else, or a record older than a day: nothing. DEBUG builds always offer Copy Log (the old run's
   install log up to the hand-off). The "Install didn't finish" notice is not shown for a self-update.

### The hand-off

iOS 26+ stages an update to a running app until it exits: a pymobiledevice3 install hung until FastSign was killed,
then finished in 11 s. On iOS 27 installd downloads the
whole IPA from FastSign's server first and only defers the last step, so FastSign can leave once every byte is sent.
The fallbacks below cover an iOS that waits for FastSign to leave before it downloads:

| Signal | What FastSign does |
|---|---|
| Server: every byte sent (`LocalServer` `.finished`) | Record stage `sent`, then after `settle` (1.5 s) the hand-off action |
| Default action `suspend-exit` | Home Screen (`UIApplication.shared.perform(#selector(NSXPCConnection.suspend))`), then `exit(0)` after `exitDelay` (1 s) |
| Apple's prompt answered, iOS shows install progress for FastSign, no request for 8 s | Home Screen only (never exit, the server must keep serving; the silent-audio keep-alive keeps the process up), keep watching. No Cancel |
| Bytes missing and none for 8 s | Same: Home Screen only, keep serving; stall limit 120 s instead of 60 s |
| Handed off but still running after 600 s | "FastSign didn't update", close it from the app switcher |
| Any failure or Cancel | Record cleared, normal failure screen |

Everything about the action lives in `SelfUpdate.HandOff` (defaults, per-iOS `standard(iOSMajor:)`) and
`InstallRun.scheduleHandOff`. DEBUG launch arguments override it without a rebuild.

### Where updates come from (pluggable)

`SelfUpdateLive.configuredSource`, first match wins:

1. DEBUG builds: `-FSSelfUpdate <value>`, where value is an http(s) link to an IPA (no version until it's
   downloaded; the pipeline still refuses anything not newer), an http(s) link ending `.json` (a feed), a `file://`
   URL inside FastSign's container, or a path relative to it such as `Documents/FastSign.ipa`. Anything outside the
   container is refused. http is allowed here for LAN tests.
2. Official builds: the Info.plist key `FSSelfUpdateFeedURL` (https only), set to
   `https://fastsign.dev/ios/latest.json`. A copy you build yourself doesn't look there, since the official build would
   replace it. FastSign checks whenever it's opened and shows "FastSign X is available" with Update, Skip This Version and Later.
3. With Beta updates on, also `FSSelfUpdateBetaFeedURL` (`https://fastsign.dev/ios/beta.json`).

Later keeps the alert quiet for a day. Update keeps only that version quiet, so a cancelled one doesn't nag. Both end
as soon as another version is running (`SelfUpdate.Snooze`), so someone on betas can update as often as there are
builds. Opening Settings always checks.

Feed JSON (`SelfUpdate.parseFeed`): `{"version": "1.2", "build": "7", "url": "FastSign-1.2.ipa", "size": 7201159,
"sha256": "<64 hex>", "notes": "What's new"}`. `url` may be relative to the feed and must be https. The IPA can be unsigned or signed by
anyone: FastSign signs it again. It should be built by `bin/build` (the iOS 27.1 SDK stamp), or the updated FastSign
runs in the pre-26 compatibility look.

### Beta updates

A setting, off by default, in Settings, on the welcome screen and in the early access note. A copy that is itself a
beta counts as on until the setting is touched. `SelfUpdate.choose` has the rules:

- On: the newest of both feeds. A Stable that overtakes the beta reaches beta users too. A missing or broken beta feed
  changes nothing.
- Off: Stable only.
- Off while a beta newer than Stable is running: nothing happens by itself. The row becomes "Return to Stable", which
  installs the published Stable over the beta through the same steps. The launch alert never offers it. Doing nothing
  is fine too: the next Stable is an ordinary update. iOS 27 installs the lower build over the higher one and keeps
  the data.

One build number counts up across both: Stable 1.1 (9), Beta 1.1 (10), Beta 1.1 (11), Stable 1.1.1 (12). A beta's
Info.plist has `FSReleaseChannel`, which is how it knows to call itself "1.1 Beta (10)".

An older Stable must be able to read what a beta saved: keep new saved fields optional, and don't give an existing one
a value the last Stable can't decode.

### DEBUG launch arguments

| Argument | Effect |
|---|---|
| `-FSSelfUpdate <link, feed, file URL or path>` | Update source (above) |
| `-FSSelfUpdateBeta <feed>` | Beta feed. With only `-FSSelfUpdate` set there is none |
| `-FSSelfUpdateAuto YES` | Check and start the update 1.5 s after launch |
| `-FSSelfUpdateSHA256 <hex>` | Expected hash of the downloaded IPA |
| `-FSSelfUpdateAllowSame YES` | Allow reinstalling the same version (hand-off tests) |
| `-FSSelfUpdateHandOff suspend-exit\|suspend\|exit\|stay` | Hand-off action; `stay` does nothing, so you can swipe FastSign away yourself |
| `-FSSelfUpdateSettle <s>` | Wait after the last byte before acting (default 1.5) |
| `-FSSelfUpdateByBrowser YES` | Behave as before iOS 26: Open Website instead of Update |
| `-FSSelfUpdateExitDelay <s>` | Home Screen to exit for `suspend-exit` (default 1) |

Saved copies of these keys are dropped at launch like the other launch keys.

### Code map

- `Engine/SelfUpdate.swift`: every decision, pure Foundation, checked in `tools/engine-linux` (SelfUpdateTests.swift).
- `Engine/SelfUpdateLive.swift`: the running copy (signed entitlements read from its own executable, profile), the
  source, the hand-off overrides, the `SelfUpdating` protocol.
- `Engine/LiveEngine.swift`: `selfUpdateReadiness`, `installSelf`.
- `Engine/InstallRun.swift`: no check scheme, pending record, hand-off, stall and progress fallbacks.
- `Model/SelfUpdateModel.swift`: the Settings row state, the relaunch notice, `AppModel.prepareSelfUpdate`.
- `bin/selfupdate-test`: host-side test helper.

## Limits

- **A future iOS that won't fetch until FastSign has exited** would break the local-server design: exiting stops the
  server. The Home-Screen-and-keep-serving fallback only helps if iOS needs FastSign out of the foreground, not dead.
- `exit(0)` and the `suspend` selector are not public API behaviour Apple promises; fine for a sideloaded app, but
  they can change between iOS releases. Exiting from the background isn't shown to the user as a crash.
- iOS's install progress for FastSign is read through LSApplicationWorkspace (private, best effort). Where it returns
  nothing (it was unreliable on iOS 27 for other apps), that fallback can't trigger; the
  300 s prompt timeout still ends it.
- Success is judged by version only. Opening FastSign while iOS 26 still holds the staged update says "wasn't
  updated" and clears the record, even if iOS then applies it.
- A bare IPA link has no version until downloaded, so the row can't say "Up to date" and a not-newer IPA is only
  refused after the download. A real source should be a feed.
- A different certificate of the same team keeps the data (Keychain group `TEAM.<bundle ID>`), but FastSign will then
  notice it was re-signed and offer Reinstall all for apps signed with the old certificate (existing behaviour).
- Not covered: a future FastSign with app extensions (nested bundle IDs follow the planner's rename, but extension
  BGTask or App Group keys aren't pinned), and Reinstall all including FastSign itself.

## How each route keeps the rule

- **FastSign itself (above):** same bundle ID, same certificate when it can, team and application-identifier checked
  before anything is installed.
- **bin/ship (development):** re-signs with the local test certificate and rewrites `CFBundleIdentifier` to the
  fixed development ID `dev.fastsign.app`. Keep the same signing team and profile for in-place updates. It also rewrites
  `BGTaskSchedulerPermittedIdentifiers` to the new bundle ID (iOS refuses continued processing task IDs that don't
  start with it), and quits FastSign first because iOS 26+ stages an update to a running app until it exits.
- **Another signer (Feather, a computer, a signing service):** sign with the same certificate and profile as last time.
  If the profile is an explicit App ID, keep that ID. If it's a wildcard, set the bundle ID to whatever FastSign had
  before (the old signer's log or the profile shows it; FastSign doesn't display it yet). Check the
  `BGTaskSchedulerPermittedIdentifiers` rewrite; without it background signing quietly falls back to the short grace
  period.
- **A new certificate from a different team:** there is no way to keep the data in place. Install the new build under
  a different bundle ID, re-add the certificate there, then delete the old copy.

## What FastSign checks

- **In the footer of Settings, About:** "A new build of FastSign keeps your certificates and apps when it has the same
  bundle ID and team as this one."

## Not tested yet

- Installing over FastSign from the website on iOS 17 and 18 (same bundle ID and certificate, so expected to keep data).
- An update signed by a different signer with the same certificate keeping the Keychain passwords (expected yes; the
  Keychain access group is the team prefix plus the bundle ID).
- An update from an ad hoc profile to a development profile of the same team (expected to keep data).
