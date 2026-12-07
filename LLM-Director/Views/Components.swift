import SwiftUI
import AppKit

func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

extension Compatibility.Level {
    var color: Color {
        switch self {
        case .native, .compatible: .green
        case .likely: .orange
        case .needsImport: .blue
        case .unsupported: .secondary
        }
    }
}

/// Small rounded label, e.g. a format or quantization.
struct Pill: View {
    var text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct CompatibilityBadge: View {
    var level: Compatibility.Level
    var body: some View {
        Label(level.label, systemImage: level.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(level.color)
    }
}

/// Compact row of engine chips showing which installed engines can run something.
struct EngineChips: View {
    @Environment(AppState.self) private var state
    var traits: ModelTraits
    var body: some View {
        HStack(spacing: 4) {
            ForEach(EngineKind.allCases) { kind in
                let c = state.compatibility(traits, kind)
                if c.level >= .needsImport {
                    let installed = state.engine(kind) != nil
                    Text(kind.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((installed ? c.level.color : Color.gray).opacity(installed ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(installed ? c.level.color : .secondary)
                        .help("\(kind.displayName): \(c.level.label)\(installed ? "" : " (not installed)")")
                }
            }
        }
    }
}

/// Monospaced text with a copy button.
struct CopyableCode: View {
    var text: String
    var title: String?
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    copyToPasteboard(text)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy")
            }
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct StatusDot: View {
    var status: ServerInstance.Status
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }
    var color: Color {
        switch status {
        case .running: .green
        case .starting: .yellow
        case .failed: .red
        case .stopped: .gray
        }
    }
}

struct EmptyStateView: View {
    var title: String
    var symbol: String
    var message: String
    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(message))
    }
}
