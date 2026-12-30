import SwiftUI

/// "Do you use NexRevokeDNS Dynamic?" with room for the UID.
struct DNSQuestionAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @ViewState private var uid = ""

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .alert("Do you use NexRevokeDNS Dynamic?", isPresented: Binding(isPresent: $model.dnsQuestion)) {
                TextField("UID", text: $uid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Turn On") { model.answerDNS(uid: uid) }
                    .disabled(NexRevokeDNS.uid(uid) == nil)
                Button("Find My UID") { openURL(NexRevokeDNS.page) }
                Button("Not Now", role: .cancel) { model.answerDNS(uid: nil) }
            } message: {
                Text("FastSign can unblock installs for you, so you don't have to change your DNS each time.")
            }
            .onChange(of: model.dnsQuestion) { _, question in if let question { uid = question.uid } }
    }
}

/// Settings' section for it.
struct DNSSection: View {
    @AppStorage(NexRevokeDNS.onKey) private var on = false
    @AppStorage(NexRevokeDNS.uidKey) private var uid = ""

    var body: some View {
        Section {
            Toggle("NexRevokeDNS Dynamic", isOn: $on)
                // The app's tint would make an on switch a white pill with a white knob.
                .tint(.green)
            if on {
                HStack {
                    Text("UID")
                    TextField("Paste it here", text: $uid)
                        .font(uid.isEmpty ? .body : Mono.font(.body))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Link("Find my UID", destination: NexRevokeDNS.page)
            }
        } footer: {
            Text(on && NexRevokeDNS.uid(uid) == nil
                 ? "Installs aren't unblocked until you add your UID."
                 : "Unblocks installs for a few minutes when you install an app. FastSign sends your UID to sideloading.net, and nothing about the app.")
        }
    }
}
