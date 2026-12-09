import SwiftUI

struct EnginesView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("LLM Director searches your login-shell PATH, Homebrew, ~/.local/bin (uv / pipx), conda and virtualenv folders, ~/.lmstudio/bin and app bundles. Python engines are also detected as importable modules.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(EngineKind.allCases) { kind in
                    EngineCard(kind: kind, installs: state.installations(kind))
                }
            }
            .padding(20)
        }
        .navigationTitle("Engines")
        .toolbar {
            Button { Task { await state.refreshEngines() } } label: {
                if state.isScanningEngines { ProgressView().controlSize(.small) } else { Label("Rescan", systemImage: "arrow.clockwise") }
            }
        }
    }
}

struct EngineCard: View {
    @Environment(AppState.self) private var state
    var kind: EngineKind
    var installs: [DetectedEngine]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: kind.symbol).font(.title2).frame(width: 30)
                    VStack(alignment: .leading) {
                        Text(kind.displayName).font(.headline)
                        Text(kind.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if installs.isEmpty {
                        Label("Not found", systemImage: "xmark.circle").foregroundStyle(.secondary)
                    } else {
                        let runnable = state.models.filter { state.compatibility($0.traits, kind).canLaunch }.count
                        VStack(alignment: .trailing) {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("\(runnable) of your models can run here").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if installs.isEmpty {
                    CopyableCode(text: kind.installHint, title: "Install")
                }
                ForEach(installs) { e in
                    let inUse = state.engine(kind)?.id == e.id
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(inUse ? "Used for launches" : "Also found").font(.caption.bold())
                                .foregroundStyle(inUse ? Color.accentColor : Color.secondary)
                            if let v = e.version { Pill(text: "v\(v)", color: .accentColor) }
                            if let f = e.flavor { Pill(text: f, color: .purple) }
                            if !inUse {
                                Button("Use This One") { state.useInstallation(e) }
                                    .controlSize(.small)
                            }
                        }
                        Text(([e.executable.path] + e.baseArguments).joined(separator: " "))
                            .font(.caption.monospaced()).textSelection(.enabled)
                        ForEach(e.evidence, id: \.self) { ev in
                            Text("• \(ev)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .padding(.leading, 38)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
