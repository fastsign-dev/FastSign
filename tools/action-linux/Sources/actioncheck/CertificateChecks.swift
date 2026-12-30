import Foundation

/// You picked a certificate for one app. Who signs it, and when does it have to be signed again?
func certificateChecks() {
    func cert(_ id: String, _ team: String, days: Double = 100, revoked: Bool? = false, profile: String? = nil) -> Certificate {
        Certificate(id: id, name: id, teamID: team, teamName: "Holder \(team)", kind: .adHoc, applicationIdentifier: "\(team).*",
                    expires: Date().addingTimeInterval(days * 86_400), deviceCount: 1, includesThisDevice: true,
                    grantedEntitlements: [], appGroups: [], revoked: revoked, checkedAt: nil, profileName: profile)
    }
    let id = "com.example.tool"
    let tool = CatalogueBuild(rawName: "Tool", bundleID: id, developer: "", version: "1.0", date: "2026-12-01", size: 1, minOS: "15.0",
                              downloadURL: URL(string: "https://e.example/tool.ipa")!, sourceName: "S", sourceURL: nil, appURL: nil,
                              pickNote: nil, feedID: "t1", displayName: "Tool", facts: nil)
    let library = cert("aaa", "AAAA"), other = cert("bbb", "BBBB")
    let model = AppModel([tool])
    model.certificates = [library, other]
    model.activeCertificate = library
    check(model.certificate(for: SignOptions())?.id == "aaa", "nothing picked: Library's certificate")

    model.start(model.request(for: tool))
    model.land(ipaID: id)
    check(model.library.first?.certificateID == "aaa", "signed by Library's")

    model.saved[id] = { var options = SignOptions(); options.certificateID = "bbb"; return options }()
    check(model.certificate(for: model.customisation(for: id))?.id == "bbb", "the picked one signs, whatever Library uses")
    check(model.customisation(for: id).isCustomised, "picking one counts as customising, so Reset to Original clears it")
    model.start(model.request(for: tool))
    model.land(ipaID: id)
    check(model.library.first?.certificateID == "bbb", "signed by the picked one")

    model.certificates = [library, cert("bbb", "BBBB", revoked: true)]
    check(model.certificate(for: model.customisation(for: id))?.id == "aaa", "a revoked one can't sign: Library's does")
    model.certificates = [library, cert("bbb", "BBBB", days: -1)]
    check(model.certificate(for: model.customisation(for: id))?.id == "aaa", "nor can one that has ended")
    model.certificates = [library]
    check(model.certificate(for: model.customisation(for: id))?.id == "aaa", "nor one that was deleted")
    model.certificates = [library, other]
    check(model.certificate(for: model.customisation(for: id))?.id == "bbb", "added back, it signs again")

    // Under the certificate's own ID an app has no choices saved: it goes by the app it is, name and all.
    model.saved[id]?.displayName = "My Tool"
    var under = model.library[0]
    under.installedBundleID = "app.example.profile"
    under.options?.certificateApp = id
    check(model.certificate(for: under)?.id == "bbb", "installed under the certificate's ID: the app's own choice")
    check(model.choices(for: under).displayName == "My Tool", "and its name, for an update from Library")
    model.saved[id]?.displayName = nil

    // The editor carries it like any other setting, for the app and for a duplicate.
    var draft = CustomiseDraft(originalID: id, originalName: "Tool", originalVersion: "1.0", remembered: model.customisation(for: id))
    check(draft.signOptions().certificateID == "bbb", "Customise opens on the picked one and keeps it")
    draft.adopt(SignOptions(), name: "Tool")
    check(draft.signOptions().certificateID == nil, "an untouched choice follows the settings it moves to")
    draft.options.certificateID = "aaa"
    draft.adopt(SignOptions(), name: "Tool")
    check(draft.signOptions().certificateID == "aaa", "an edited one stays")

    let json = try? JSONEncoder().encode(model.customisation(for: id))
    check(json.flatMap { try? JSONDecoder().decode(SignOptions.self, from: $0) }?.certificateID == "bbb", "it survives being saved")
    check((try? JSONDecoder().decode(SignOptions.self, from: Data("{}".utf8)))?.certificateID == nil, "settings saved before it still load")

    let twin = cert("aaa.1", "AAAA", profile: "Second")
    model.certificates = [library, other, twin]
    check(model.certificateLabel(twin) == "Second" && model.certificateLabel(other) == Certificate.Kind.adHoc.title,
          "two that look alike go by their profile's name")
}
