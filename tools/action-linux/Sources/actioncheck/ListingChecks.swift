import Foundation

// Some repos list an app under another app's bundle ID, so you can't trust that alone. TubeVault has YTMACE, which is
// YouTube Music, as com.google.ios.youtube. AppTesters has Widgy as boomer.Smart-Video. What's inside the IPA is right.
// These are the real rows.

private let youtube = "com.google.ios.youtube", music = "com.google.ios.youtubemusic"
private let captions = "boomer.Smart-Video", widgy = "com.woodsign.Widgy"

private func row(_ id: String, _ tweak: String, _ name: String, listed: String, app: String? = nil, ipaID: String? = nil,
                 inspected: Bool = true, version: String, file: String) -> CatalogueBuild {
    var json: [String: Any] = ["id": id, "tweak": tweak, "displayName": name, "bundleID": listed, "version": version,
                               "date": "2026-12-19", "dev": "TubeVault", "ipa": "https://repo.example/\(file).ipa"]
    json["app"] = app
    json["ipaBundleID"] = ipaID
    if inspected { json["slices"] = [["arch": "arm64", "encrypted": false]] }
    let row = try! JSONDecoder().decode(FeedRow.self, from: JSONSerialization.data(withJSONObject: json))
    return FeedParse.build(from: row, hostedBase: nil)!
}

private let ytkace = row("yt1", "YouTube (YTKACE 1.3.1)", "YouTube", listed: youtube, version: "21.51.1", file: "ytkace")
private let ytkaceOld = row("yt0", "YouTube (YTKACE 1.3.0)", "YouTube", listed: youtube, version: "21.50.4", file: "ytkace-old")
private let ytmace = row("ytm1", "YTMACE (0.2.0)", "YouTube Music", listed: youtube, app: music, ipaID: music,
                         version: "9.51.1", file: "ytmace")
/// Before the server has looked inside the IPA.
private let ytmaceUnread = row("ytm1", "YTMACE (0.2.0)", "YouTube Music", listed: youtube, app: music, inspected: false,
                               version: "9.51.1", file: "ytmace")
private let ytmaceOld = row("ytm0", "YouTube Music (YTMACE 0.1.4)", "YouTube Music", listed: music, version: "9.50.2", file: "ytmace-old")
private let captionsApp = row("cap", "Captions", "Captions", listed: captions, version: "13.48.0", file: "captions")
/// The feed may know the ID inside the IPA without filing the build elsewhere.
private let widgyApp = row("wid", "Widgy", "Widgy", listed: captions, ipaID: widgy, version: "27.1", file: "widgy")
/// A fork with an ID of its own, filed under the app it is a build of.
private let forkID = "app.pegasus6716.nectarine107"
private let spotify = row("sp1", "Spotify", "Spotify", listed: "com.spotify.client", version: "9.1.8", file: "spotify")
private let fork = row("sp2", "EeveeSpotify", "Spotify", listed: forkID, app: "com.spotify.client", version: "9.1.8", file: "eevee")

@MainActor private func install(_ build: CatalogueBuild, as ipaID: String, in model: AppModel, options: SignOptions? = nil) {
    model.start(model.request(for: build, options: options))
    model.land(ipaID: ipaID)
}

@MainActor func listingChecks() {
    for music1 in [ytmace, ytmaceUnread] {
        let how = music1.facts?.ipaBundleID == nil ? "IPA not read yet" : "IPA read"
        let model = AppModel([ytkace, ytkaceOld, music1, ytmaceOld])
        let page = model.catalogue.group(for: music)!
        check(page.rowBuild.id == music1.id, "\(how): YouTube Music's page opens on YTMACE: \(page.rowBuild.id)")
        install(ytkace, as: youtube, in: model)
        check(model.pageAction(for: ytkace) == .reinstall, "\(how): YouTube installed is Reinstall")
        check(model.pageAction(for: ytkaceOld) == .reinstall, "\(how): an older YouTube build is too")
        check(model.pageAction(for: music1) == .get, "\(how): YouTube installed, YouTube Music is Get: \(model.pageAction(for: music1))")
        check(model.pageAction(for: ytmaceOld) == .get, "\(how): YouTube Music under its own ID is Get")

        install(music1, as: music, in: model)
        check(model.pageAction(for: ytmaceOld) == .reinstall, "\(how): YouTube Music installed is Reinstall: \(model.pageAction(for: ytmaceOld))")
        check(model.pageAction(for: ytkace) == .reinstall, "\(how): YouTube still is")
        let record = model.library.first { $0.installedBundleID == music }
        check(record?.secondCopy == false, "\(how): YouTube Music isn't a copy of YouTube")
        check(record.map { model.update(for: $0) == nil } ?? false, "\(how): YouTube is no update for YouTube Music")
    }

    // YouTube Music alone: YouTube isn't installed, and its Get isn't the one running.
    var model = AppModel([ytkace, ytmace, ytmaceOld])
    model.start(model.request(for: ytmace))
    check(model.pageAction(for: ytmace) == .progress, "YouTube Music installing shows progress")
    check(model.pageAction(for: ytkace) == .blocked, "YouTube doesn't show YouTube Music's progress: \(model.pageAction(for: ytkace))")
    model.land(ipaID: music)
    check(model.pageAction(for: ytmace) == .reinstall, "the YTMACE just installed is Reinstall: \(model.pageAction(for: ytmace))")
    check(model.pageAction(for: ytkace) == .get, "YouTube Music installed, YouTube is Get: \(model.pageAction(for: ytkace))")

    // YouTube's customisation is YouTube's.
    model = AppModel([ytkace, ytmace, ytmaceOld])
    model.saved[youtube] = { var options = SignOptions(); options.displayName = "Tube"; return options }()
    check(model.request(for: ytmace).options.displayName == nil, "YouTube's name isn't given to YouTube Music")

    // The same with a listing the feed hasn't moved.
    model = AppModel([captionsApp, widgyApp])
    install(captionsApp, as: captions, in: model)
    check(model.pageAction(for: widgyApp) == .get, "Captions installed, Widgy is Get: \(model.pageAction(for: widgyApp))")
    install(widgyApp, as: widgy, in: model)
    check(model.pageAction(for: widgyApp) == .reinstall, "Widgy installed is Reinstall: \(model.pageAction(for: widgyApp))")
    check(model.library.first.map { model.update(for: $0) == nil } ?? false, "Captions is no update for Widgy")

    // Saved before we knew that. YouTube Music is in here as a copy of YouTube.
    model = AppModel([ytkace, ytmace, ytmaceOld])
    model.library = [InstalledApp(installedBundleID: music, originalBundleID: youtube, canonicalBundleID: youtube, name: "YouTube",
                                  variant: "YTMACE 0.1.4", version: "9.50.2", downloadURL: nil, secondCopy: true,
                                  installedAt: Date(), options: SignOptions())]
    model.installedBundles = [music]
    check(model.update(for: model.library[0])?.id == ytmace.id,
          "an earlier YouTube Music updates to YouTube Music: \(model.update(for: model.library[0])?.id ?? "none")")
    check(model.pageAction(for: ytmace) == .update, "and its page says so: \(model.pageAction(for: ytmace))")
    check(model.pageAction(for: ytkace) == .get, "and YouTube's is Get")

    // A fork under an ID of its own stays findable and updatable, beside the real app or not.
    model = AppModel([spotify, fork])
    install(fork, as: forkID, in: model)
    check(model.pageAction(for: fork) == .reinstall, "an installed fork is Reinstall")
    check(model.pageAction(for: spotify) == .get, "the app itself is Get beside its fork")
    check(model.catalogue.group(for: forkID)?.id == "com.spotify.client", "the fork's listed ID still finds its app")
    let newer = row("sp3", "EeveeSpotify", "Spotify", listed: forkID, app: "com.spotify.client", version: "9.2.0", file: "eevee2")
    let later = AppModel([spotify, fork, newer])
    later.library = model.library
    check(later.update(for: later.library[0])?.id == "sp3", "a fork finds its update")

    // A source can list an ID that isn't in the IPA. Updates still come from there.
    var sourced = row("src", "Thing", "Thing", listed: "com.thing.listed", inspected: false, version: "1.0", file: "thing")
    sourced.feedID = nil; sourced.sourceID = "mine"; sourced.facts = nil
    var sourcedNewer = sourced
    sourcedNewer.version = "2.0"; sourcedNewer.downloadURL = URL(string: "https://repo.example/thing2.ipa")!
    model = AppModel([sourced])
    install(sourced, as: "com.thing.real", in: model)
    // Nobody has looked inside the new file yet, so nothing is offered.
    let unseen = AppModel([sourced, sourcedNewer])
    unseen.library = model.library
    check(unseen.update(for: unseen.library[0]) == nil, "a source's file isn't an update before it was looked at")
    sourcedNewer.peeked = PeekedFiles(names: [])
    let refreshed = AppModel([sourced, sourcedNewer])
    check(refreshed.catalogue.group(for: "com.thing.listed")?.builds.count == 2, "both listings are there")
    refreshed.library = model.library
    check(refreshed.update(for: refreshed.library[0])?.version == "2.0", "an app installed under another ID finds its update")

    // Copies.
    model = AppModel([ytkace, ytmace, ytmaceOld])
    var copy = SignOptions()
    copy.bundleID = youtube + ".2"; copy.secondCopy = true
    install(ytkace, as: youtube, in: model, options: copy)
    check(model.library[0].secondCopy && model.library[0].originalBundleID == youtube, "a copy is a copy of YouTube")
    check(model.pageAction(for: ytkace) == .get, "a copy alone leaves YouTube's Get")
    check(model.update(for: model.library[0]) == nil, "a current copy has no update")
    copy.bundleID = music + ".2"
    install(ytmace, as: music, in: model, options: copy)
    check(model.library[0].secondCopy && model.library[0].originalBundleID == music,
          "a copy of YTMACE is a copy of YouTube Music: \(model.library[0].originalBundleID)")

    // Use certificate ID: the certificate has one bundle ID, whichever app goes in it.
    let team = "TEAM000001", certID = "app.example.profile"
    let cert = Certificate(id: "c", name: "", teamID: team, teamName: "", kind: .adHoc, applicationIdentifier: "\(team).\(certID)",
                           expires: .distantFuture, deviceCount: 1, grantedEntitlements: [], appGroups: [])
    for (first, ipaID, other) in [(ytkace, youtube, ytmace), (ytmace, music, ytkace)] {
        model = AppModel([ytkace, ytmace, ytmaceOld])
        model.activeCertificate = cert
        let choice = model.certificateChoice(for: first)
        check(choice?.id == certID, "\(first.rawName): certificate ID offered")
        model.get(first, using: choice)
        model.land(ipaID: ipaID)
        check(model.pageAction(for: first, choice: choice) == .reinstall,
              "\(first.rawName) under the certificate's ID is Reinstall: \(model.pageAction(for: first, choice: choice))")
        let action = model.pageAction(for: other, choice: model.certificateChoice(for: other))
        check(action == .get, "\(other.rawName) isn't what the certificate's ID holds: \(action)")
        check(model.pageAction(for: other) == .get, "\(other.rawName) under its own ID is Get")
    }
    // A record saved when the listing's ID was taken at its word.
    model = AppModel([ytkace, ytmace, ytmaceOld])
    model.activeCertificate = cert
    var forced = SignOptions()
    forced.bundleID = certID; forced.certificateApp = music; forced.notifications = false
    model.library = [InstalledApp(installedBundleID: certID, originalBundleID: youtube, canonicalBundleID: youtube, name: "YouTube Music",
                                  variant: "YTMACE 0.2.0", version: "9.51.1", downloadURL: ytmace.downloadURL, secondCopy: true,
                                  installedAt: Date(), options: forced)]
    model.installedBundles = [certID]
    check(model.pageAction(for: ytkace, choice: model.certificateChoice(for: ytkace)) == .get,
          "YouTube Music under the certificate's ID doesn't make YouTube installed")
    check(model.pageAction(for: ytmace, choice: model.certificateChoice(for: ytmace)) == .reinstall, "and YouTube Music is Reinstall")

    // If your only copy of the app is on the certificate's ID, the switch starts on.
    model = AppModel([ytkace, ytmace, ytmaceOld])
    model.activeCertificate = cert
    func status(_ app: String) -> CertificateIDPolicy.Status { model.certificateStatus(id: certID, app: app, team: team) }
    check(status(youtube) == .uncertain, "no record and iOS can't say: not taken by anyone: \(status(youtube))")
    check(model.installedChoice(for: ytkace) == nil, "nothing installed: the switch starts off")
    model.get(ytkace, using: model.certificateChoice(for: ytkace))
    model.land(ipaID: youtube)
    model.library[0].teamID = team
    check(status(youtube) == .existing && status(music) == .occupied, "installed: this app's to replace, another app's to leave alone")
    let held = model.installedChoice(for: ytkace)
    check(held?.id == certID, "installed under the certificate's ID: the switch starts on")
    check(model.installedChoice(for: ytmace) == nil, "but not on another app's page")
    check(model.pageAction(for: ytkace, choice: held) == .reinstall, "its row says Reinstall")
    model.perform(.update, build: ytkace, choice: held)
    check(model.session?.request.options.bundleID == certID, "an update goes over that copy")
    model.session = nil
    var ownCopy = model.library[0]
    ownCopy.installedBundleID = youtube; ownCopy.options = nil; ownCopy.secondCopy = false
    model.library.append(ownCopy); model.installedBundles.insert(youtube)
    check(model.installedChoice(for: ytkace) == nil, "with the app's own copy there too, the page is about that one")
    model.library.removeLast(); model.installedBundles = []
    check(model.installedChoice(for: ytkace) == nil && status(youtube) == .uncertain, "deleted: off, and not called installed")
    check(status(music) == .left && !status(music).blocked, "an old record that can't be checked asks, and doesn't block")
    model.library[0].checkScheme = "fsck01"
    check(status(music) == .uncertain, "a check scheme that stopped answering frees the ID for another app")

    // An imported file goes by the ID inside it.
    var imported = ytkace
    imported.feedID = nil; imported.facts = nil; imported.downloadURL = URL(fileURLWithPath: "/imports/a/YouTube.ipa")
    model = AppModel([ytkace, ytmace])
    model.start(InstallRequest(bundleID: youtube, options: SignOptions(), app: nil, build: imported))
    model.land(ipaID: youtube)
    check(model.pageAction(for: imported) == .reinstall, "an imported app is Reinstall: \(model.pageAction(for: imported))")
    check(model.pageAction(for: ytmace) == .get, "an imported YouTube isn't YouTube Music")

    // And its page offers the certificate's ID like the feed's own page does.
    model = AppModel([ytkace, ytmace])
    model.activeCertificate = cert
    let offered = model.certificateChoice(for: imported)
    check(offered?.id == certID && offered?.app == youtube && offered?.suggested == true, "an imported YouTube is offered the certificate's ID")
    check(model.installedChoice(for: imported) == nil, "and the switch starts off")
    model.get(imported, using: offered)
    check(model.session?.request.options.bundleID == certID, "it installs under the certificate's ID")
    model.land(ipaID: youtube)
    check(model.pageAction(for: imported, choice: offered) == .reinstall, "and is Reinstall after: \(model.pageAction(for: imported, choice: offered))")
    var elsewhere = imported
    elsewhere.downloadURL = URL(string: "https://repo.example/YouTube.ipa")!
    check(model.certificateChoice(for: elsewhere)?.suggested == false, "from someone else's source it's only in Customise")

    // Any other app has it in Customise.
    let toolID = "com.example.tool"
    var tool = elsewhere
    tool.listedBundleID = nil; tool.canonicalAppID = nil; tool.bundleID = toolID; tool.rawName = "Tool"
    model = AppModel([ytkace, tool])
    check(model.certificateChoice(for: tool) == nil, "no certificate, no switch")
    var wildcard = cert
    wildcard.applicationIdentifier = "\(team).*"
    model.activeCertificate = wildcard
    check(model.certificateChoice(for: tool) == nil, "a wildcard certificate has no ID of its own")
    model.activeCertificate = cert
    let custom = model.certificateChoice(for: tool)
    check(custom?.id == certID && custom?.app == toolID && custom?.suggested == false, "another app has the switch, only in Customise")
    check(model.installedChoice(for: tool) == nil, "and it starts off")
    model.get(tool, using: custom)
    check(model.session?.request.options.bundleID == certID, "on, it installs under the certificate's ID")
    model.land(ipaID: toolID)
    model.library[0].teamID = team
    check(model.installedChoice(for: tool) == custom, "after that it starts on")
    check(model.pageAction(for: tool, choice: custom) == .reinstall, "and the button is about that copy")
    check(status(youtube) == .occupied, "YouTube can't have the ID as well")

    // Typed in before there was a switch: that made a copy with its own settings, so the page leaves it alone.
    model.library[0].options?.certificateApp = nil
    check(model.installedChoice(for: tool) == nil, "a copy with the ID typed in stays a copy")
    check(status(toolID) == .existing, "but the switch can still take it over")
}
