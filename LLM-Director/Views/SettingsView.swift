import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var token = ""
    @State private var tokenSaved = Keychain.storedTokenInKeychain()

    var body: some View {
        Form {
            Section("Hugging Face") {
                SecureField("Access token", text: $token, prompt: Text(tokenSaved ? "Saved in Keychain" : "hf_…"))
                HStack {
                    Button("Save to Keychain") {
                        Keychain.setHuggingFaceToken(token)
                        tokenSaved = !token.isEmpty
                        token = ""
                    }
                    .disabled(token.isEmpty)
                    Button("Remove") { Keychain.setHuggingFaceToken(nil); tokenSaved = false }
                        .disabled(!tokenSaved)
                }
                Text("Needed only for gated or private repos. Without one, LLM Director also uses HF_TOKEN or the token saved by `hf auth login`.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Download location", value: ModelScanner.huggingFaceHub.path)
            }

            Section("Extra model folders") {
                ForEach(state.customFolders, id: \.self) { url in
                    HStack {
                        Text(url.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) { state.removeCustomFolder(url) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { panel.urls.forEach(state.addCustomFolder) }
                }
                Text("Always scanned: Hugging Face cache, \(ModelScanner.ollamaModels.path), ~/.lmstudio/models.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 420)
    }
}
