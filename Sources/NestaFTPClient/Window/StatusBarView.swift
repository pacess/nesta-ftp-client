import NestaCore
import SwiftUI

/// One-line status bar (§5.3): items/selection, free space, connected time, connection info,
/// transfers + speed, optionally the last log line. Items can be hidden via the context menu.
struct StatusBarView: View {
    @ObservedObject var model: WindowModel
    @ObservedObject var session: ConnectionSession
    @ObservedObject var browser: BrowserModel
    @ObservedObject var queue: TransferQueue
    @ObservedObject var logStore: LogStore
    @Environment(\.theme) private var theme

    @AppStorage("status.showItems") private var showItems = true
    @AppStorage("status.showFreeSpace") private var showFreeSpace = true
    @AppStorage("status.showConnectedTime") private var showTime = true
    @AppStorage("status.showConnectionInfo") private var showInfo = true
    @AppStorage("status.showTransfers") private var showTransfers = true
    @AppStorage(Pref.showLastLog) private var showLastLog = false

    var body: some View {
        HStack(spacing: 14) {
            if showItems, session.isConnected { Text(itemsText) }
            if showFreeSpace, session.isConnected {
                Text("status.freeSpace \(freeSpaceText)")
            }
            if showLastLog, let e = logStore.last {
                Label { Text(verbatim: e.action.localized).truncationMode(.middle) } icon: { LogIcon(result: e.result) }
            }
            Spacer(minLength: 8)
            if showTransfers, queue.activeCount + queue.queuedCount > 0 {
                Text("status.transfers \(queue.activeCount) \(queue.queuedCount)")
                if queue.totalSpeed > 0 {
                    Text(verbatim: "\(ByteCountFormatter.string(fromByteCount: Int64(queue.totalSpeed), countStyle: .file))/s")
                        .monospacedDigit()
                }
            }
            if showInfo { connectionInfo }
            if showTime, let since = session.connectedSince {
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
            Toggle("status.toggle.lastLog", isOn: $showLastLog)
        }
    }

    private var hostText: String { session.profile?.host ?? "" }
    private var freeSpaceText: String {
        browser.freeSpace.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "—"
    }

    private var itemsText: String {
        let count = browser.visibleItems.count
        let items = String(localized: "status.items \(count)")
        guard !browser.selection.isEmpty else { return items }
        let selected = String(localized: "status.selected \(browser.selection.count)")
        return String(localized: "status.itemsAndSelection \(items) \(selected)")
    }

    @ViewBuilder private var connectionInfo: some View {
        switch session.state {
        case .disconnected:
            Label("status.disconnected", systemImage: "bolt.horizontal.circle")
        case .connecting, .authenticating:
            Label { Text("status.connecting \(hostText)") } icon: { ProgressView().controlSize(.mini) }
        case .connected:
            if let p = session.profile {
                let encrypted = p.protocolKind.isEncrypted
                HStack(spacing: 4) {
                    Image(systemName: encrypted ? "lock.fill" : "lock.open")
                        .accessibilityLabel(Text(encrypted ? "status.encrypted" : "status.notEncrypted"))
                    Text(verbatim: "\(p.protocolKind.displayName) · \(p.host):\(p.port)")
                }
            }
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}

/// Result icon: shape + colour, never colour alone (§9).
struct LogIcon: View {
    let result: LogResult
    var body: some View {
        switch result {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel(Text("log.result.success"))
        case .failure: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel(Text("log.result.failure"))
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel(Text("log.result.warning"))
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityLabel(Text("log.result.info"))
        }
    }
}
