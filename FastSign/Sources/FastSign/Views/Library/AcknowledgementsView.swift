import SwiftUI

/// Everyone else's code in here, with their full licences.
struct AcknowledgementsView: View {
    struct Notice: Identifiable {
        var name: String
        var use: String
        var licence: String
        var resource: (name: String, ext: String?, folder: String?)
        var id: String { name }

        var text: String {
            let url = Bundle.module.url(forResource: resource.name, withExtension: resource.ext, subdirectory: resource.folder)
            return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The licence text is missing from this copy of FastSign."
        }
    }

    static var notices: [Notice] { [
        Notice(name: "Burrow", use: "Signs apps with Burrow by selnea", licence: "AGPL 3.0", resource: ("Burrow", "txt", "Notices")),
        Notice(name: "ElleKit", use: "Added to tweaked apps that need Cydia Substrate", licence: "BSD 3-Clause",
               resource: ("LICENSE", nil, "ElleKit")),
        Notice(name: "FilePickerFixer", use: "Fixes importing files in apps, by VoidyWay", licence: "AGPL 3.0",
               resource: ("FilePickerFixer", "txt", "Notices")),
        Notice(name: "zsign", use: "Signs apps on this \(Device.name)", licence: "MIT", resource: ("zsign", "txt", "Notices")),
        Notice(name: "OpenSSL", use: "Certificate and signing cryptography", licence: "Apache 2.0", resource: ("OpenSSL", "txt", "Notices")),
        Notice(name: "FastSign Mono", use: "Based on IBM Plex Mono", licence: "SIL Open Font License 1.1",
               resource: ("FastSignMono-OFL", "txt", nil)),
    ] }

    var body: some View {
        List {
            Section {
                ForEach(Self.notices) { notice in
                    NavigationLink {
                        LicenceTextView(notice: notice)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.name)
                            Text("\(notice.use) · \(notice.licence)").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            } footer: {
                Text("FastSign includes this software. Each licence applies to its own part only.")
            }
        }
        .listSectionSpacing(Theme.groupGap)
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenceTextView: View {
    var notice: AcknowledgementsView.Notice

    var body: some View {
        ScrollView {
            Text(notice.text)
                .font(Mono.font(.footnote))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        .background(Theme.sheet)
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
