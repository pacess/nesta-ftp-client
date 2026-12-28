import SwiftUI

/// Server popover (§5.1 item 1): colour marker + name; single click connects.
/// Prototype C lists demo profiles; add / edit / delete come in Phase 2.
struct ProfilePopover: View {
    @ObservedObject var model: WindowModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("profiles.title")
                .font(.headline)
                .padding([.horizontal, .top], 12)
                .padding(.bottom, 6)

            ForEach(DemoData.profiles) { p in
                Button {
                    model.showServers = false
                    model.connect(p)
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(Color(nsColor: p.color.nsColor)).frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: p.name)
                            Text(verbatim: "\(p.proto) · \(p.host)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.connection.profile == p {
                            Image(systemName: "checkmark")
                                .accessibilityLabel(Text("profiles.current"))
                        }
                    }
                    .contentShape(Rectangle())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }

            Divider().padding(.vertical, 6)

            HStack {
                Button { } label: { Label("profiles.add", systemImage: "plus") }
                    .help(Text("profiles.add"))
                Button { } label: { Label("profiles.edit", systemImage: "pencil") }
                    .help(Text("profiles.edit"))
                Button { } label: { Label("profiles.delete", systemImage: "minus") }
                    .help(Text("profiles.delete"))
                Spacer()
                if model.connection.profile != nil {
                    Button("profiles.disconnect") {
                        model.showServers = false
                        model.disconnect()
                    }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding([.horizontal, .bottom], 12)
        }
        .frame(width: 300)
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
    }
}
