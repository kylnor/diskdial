import SwiftUI

struct SSHConnectionSheet: View {
    var onSave: (SSHConnection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var root = "~"

    private var connection: SSHConnection {
        SSHConnection(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : name,
                      host: host.trimmingCharacters(in: .whitespacesAndNewlines), root: root)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Connect over SSH", systemImage: "server.rack")
                .font(.title2.weight(.semibold))
            Text("Scan storage where it lives. DiskDial runs a temporary metadata scanner on the server; your files stay there.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Name", text: $name, prompt: Text("Home server"))
                TextField("SSH host", text: $host, prompt: Text("alias or user@hostname"))
                TextField("Server folder", text: $root, prompt: Text(verbatim: "/home/user"))
            }
            .textFieldStyle(.roundedBorder)
            Text("Uses your Mac’s SSH configuration and keys. Python 3 must be available on the server. First connect once in Terminal to verify its host key; DiskDial never accepts an unknown key automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let warning = connection.validationMessage {
                Text(warning).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and Scan") { onSave(connection); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(connection.validationMessage != nil)
            }
        }
        .padding(28)
        .frame(width: 500)
    }
}
