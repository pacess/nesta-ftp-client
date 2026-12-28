import SwiftUI

/// One-line status bar (§5.3): items/selection, free space, connected time, connection info, transfers.
struct StatusBarView: View {
    @ObservedObject var model: WindowModel
    @Environment(\.theme) private var theme

    @AppStorage("status.showItems") private var showItems = true
    @AppStorage("status.showFreeSpace") private var showFreeSpace = true
    @AppStorage("status.showConnectedTime") private var showTime = true
    @AppStorage("status.showConnectionInfo") private var showInfo = true
    @AppStorage("status.showTransfers") private var showTransfers = true

    var body: some View {
        HStack(spacing: 14) {
            if showItems {
                Text(itemsText)
            }
            if showFreeSpace {
                // Real value comes from statvfs@openssh.com in Phase 6; "—" when unsupported.
                Text("status.freeSpace \("—")")
            }
            Spacer(minLength: 8)
            if showTransfers {
                Text("status.transfers \(model.activeTransfers) \(model.queuedTransfers)")
            }
            if showInfo {
                connectionInfo
            }
            if showTime, case .connected(_, let since) = model.connection {
                TimelineView(.periodic(from: since, by: 1)) { ctx in
                    Text(Self.elapsed(from: since, to: ctx.date))
                        .monospacedDigit()
                        .accessibilityLabel(Text("status.connectedTime"))
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color(nsColor: theme.chromeSecondaryText))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: theme.chrome))
        .overlay(alignment: .top) { Divider() }
        .contextMenu {
            Toggle("status.toggle.items", isOn: $showItems)
            Toggle("status.toggle.freeSpace", isOn: $showFreeSpace)
            Toggle("status.toggle.connectedTime", isOn: $showTime)
            Toggle("status.toggle.connectionInfo", isOn: $showInfo)
            Toggle("status.toggle.transfers", isOn: $showTransfers)
        }
    }

    private var itemsText: String {
        let count = model.visibleItems.count
        let items = String(localized: "status.items \(count)")
        guard model.selectedCount > 0 else { return items }
        let selected = String(localized: "status.selected \(model.selectedCount)")
        return String(localized: "status.itemsAndSelection \(items) \(selected)")
    }

    @ViewBuilder private var connectionInfo: some View {
        switch model.connection {
        case .disconnected:
            Label("status.disconnected", systemImage: "bolt.horizontal.circle")
        case .connecting(let p):
            Label { Text("status.connecting \(p.host)") } icon: { ProgressView().controlSize(.mini) }
        case .connected(let p, _):
            let encrypted = p.proto != "FTP"
            HStack(spacing: 4) {
                Image(systemName: encrypted ? "lock.fill" : "lock.open")
                    .accessibilityLabel(Text(encrypted ? "status.encrypted" : "status.notEncrypted"))
                Text(verbatim: "\(p.proto) · \(p.host):\(p.port)")
            }
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}
