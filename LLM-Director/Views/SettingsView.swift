import SwiftUI
import AppKit

struct SettingsView: View {
    var body: some View {
        TabView {
            HuggingFaceSettings()
                .tabItem { Label("Hugging Face", systemImage: "person.crop.circle") }
            FolderSettings()
                .tabItem { Label("Model Folders", systemImage: "folder") }
        }
        .frame(width: 560, height: 440)
    }
}

/// Hugging Face sign-in: paste an access token, verified against /api/whoami-v2 and stored in the Keychain.
struct HuggingFaceSettings: View {
    @Environment(AppState.self) private var state
    @State private var token = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        Form {
            Section("Account") {
                if let account = state.hfAccount {
                    LabeledContent("Signed in as") {
                        Text(account.fullName.map { "\($0) (@\(account.name))" } ?? "@\(account.name)")
                    }
                    if let name = account.tokenName {
                        LabeledContent("Token", value: "\(name)\(account.tokenRole.map { " · \($0)" } ?? "")")
                    }
                    if let source = state.hfTokenSource {
                        LabeledContent("Token source", value: source.rawValue)
                    }
                    if state.hfTokenSource == .keychain {
                        Button("Sign Out", role: .destructive) { Task { await state.signOutOfHuggingFace() } }
                    } else {
                        Text(state.hfTokenSource == .environment
                             ? "Using HF_TOKEN from the environment. Unset it to use a different account."
                             : "Using the token saved by the `hf` command-line tool. Run `hf auth logout` to remove it, or paste a different token below to override it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if let err = state.hfAccountError {
                    Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text("Not signed in. Public models download without an account; gated models (such as Llama or Gemma) and private repos need one.")
                        .foregroundStyle(.secondary)
                }
            }

            Section(state.hfAccount == nil ? "Sign in" : "Use a different token") {
                Text("1. Create a **Read** token on Hugging Face.\n2. Paste it here. LLM Director checks it and saves it to your Keychain.")
                    .font(.callout)
                Link(destination: HuggingFaceClient.newTokenURL) {
                    Label("Create a token on huggingface.co", systemImage: "arrow.up.right.square")
                }
                SecureField("Access token", text: $token, prompt: Text("hf_…"))
                    .onSubmit(signIn)
                HStack {
                    Button(action: signIn) {
                        if isWorking { ProgressView().controlSize(.small) } else { Text("Verify & Sign In") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
                Text("For gated models you must also accept the model's license on its Hugging Face page while signed in there.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Download location", value: ModelScanner.huggingFaceHub.path)
            }
        }
        .formStyle(.grouped)
        .task { await state.refreshHFAccount() }
    }

    private func signIn() {
        let candidate = token
        isWorking = true
        error = nil
        Task {
            do {
                try await state.signInToHuggingFace(token: candidate)
                token = ""
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}

struct FolderSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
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
    }
}

/// Toolbar button showing the Hugging Face account; opens Settings.
struct HFAccountButton: View {
    @Environment(AppState.self) private var state
    var body: some View {
        SettingsLink {
            if let account = state.hfAccount {
                Label("@\(account.name)", systemImage: "person.crop.circle.badge.checkmark")
            } else {
                Label("Sign in to Hugging Face", systemImage: "person.crop.circle.badge.plus")
            }
        }
        .labelStyle(.titleAndIcon)
        .help(state.hfAccount == nil ? "Add a Hugging Face token for gated and private models" : "Hugging Face account settings")
    }
}
