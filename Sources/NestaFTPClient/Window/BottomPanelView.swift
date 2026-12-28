import AppKit
import NestaCore
import SwiftUI
import UniformTypeIdentifiers

/// Collapsible bottom panel holding the transfer queue and the log (§5.4).
struct BottomPanelView: View {
    @ObservedObject var model: WindowModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(selection: $model.bottomPanelTab) {
                    Text("panel.queue").tag(BottomPanelTab.queue)
                    Text("panel.log").tag(BottomPanelTab.log)
                } label: { EmptyView() }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityLabel(Text("panel.accessibility"))

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { model.showBottomPanel = false }
                } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.borderless)
                .help(Text("panel.hide"))
                .accessibilityLabel(Text("panel.hide"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            switch model.bottomPanelTab {
            case .queue: QueuePanel(queue: model.queue)
            case .log: LogPanel(store: model.logStore)
            }
        }
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
    }
}

// MARK: - Transfer queue (§7.1)

struct QueuePanel: View {
    @ObservedObject var queue: TransferQueue

    var body: some View {
        VStack(spacing: 0) {
            if queue.tasks.isEmpty {
                Text("panel.queue.empty").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(queue.tasks) { t in TransferRow(task: t, queue: queue) }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
            }
            Divider()
            HStack {
                Text("queue.summary \(queue.activeCount) \(queue.queuedCount)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("queue.cancelAll") { queue.cancelAll() }.disabled(!queue.hasUnfinished)
                Button("queue.clearFinished") { queue.clearFinished() }
                    .disabled(!queue.tasks.contains { $0.status.isFinished })
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
    }
}

struct TransferRow: View {
    @ObservedObject var task: TransferTask
    let queue: TransferQueue

    var body: some View {
        HStack(spacing: 10) {
            statusIcon.frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: task.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(verbatim: "\(task.source.label) → \(task.destination.label)").font(.caption).foregroundStyle(.secondary)
                }
                if task.status == .running || task.status == .paused || task.status == .retrying {
                    ProgressView(value: task.progress).controlSize(.small)
                }
                HStack(spacing: 8) {
                    Text(statusText).font(.caption).foregroundStyle(statusColor)
                    if let w = task.warning {
                        Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                    Text(sizeText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            controls
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var sizeText: String {
        let total = ByteCountFormatter.string(fromByteCount: Int64(clamping: task.size), countStyle: .file)
        guard task.status == .running || task.status == .paused else { return total }
        let done = ByteCountFormatter.string(fromByteCount: Int64(clamping: task.transferred), countStyle: .file)
        var s = "\(done) / \(total)"
        if task.bytesPerSecond > 0 { s += " · \(ByteCountFormatter.string(fromByteCount: Int64(task.bytesPerSecond), countStyle: .file))/s" }
        if let r = task.secondsRemaining, r.isFinite {
            let f = DateComponentsFormatter()
            f.unitsStyle = .abbreviated
            f.allowedUnits = r >= 3600 ? [.hour, .minute] : [.minute, .second]
            s += " · " + (f.string(from: r) ?? "")
        }
        return s
    }

    private var statusText: String {
        switch task.status {
        case .queued: return String(localized: "transfer.status.queued")
        case .running: return String(localized: "transfer.status.running")
        case .completed: return String(localized: "transfer.status.completed")
        case .skipped: return String(localized: "transfer.status.skipped")
        case .failed(let r): return String(localized: "transfer.status.failed \(r)")
        case .cancelled: return String(localized: "transfer.status.cancelled")
        case .paused: return String(localized: "transfer.status.paused")
        case .retrying: return String(localized: "transfer.status.retrying")
        }
    }

    private var statusColor: Color {
        if case .failed = task.status { return .red }
        return .secondary
    }

    @ViewBuilder private var statusIcon: some View {
        switch task.status {
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled, .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .paused: Image(systemName: "pause.circle").foregroundStyle(.secondary)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running, .retrying:
            Image(systemName: task.kind == .upload ? "arrow.up.circle" : task.kind == .download ? "arrow.down.circle" : "arrow.left.arrow.right.circle")
                .foregroundStyle(.blue)
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 4) {
            switch task.status {
            case .running, .queued, .retrying:
                iconButton("pause.fill", "transfer.pause") { queue.pause(task) }
                iconButton("xmark", "transfer.cancel") { queue.cancel(task) }
            case .paused:
                iconButton("play.fill", "transfer.resume") { queue.resume(task) }
                iconButton("xmark", "transfer.cancel") { queue.cancel(task) }
            case .failed, .cancelled:
                iconButton("arrow.clockwise", "transfer.retry") { queue.retry(task) }
            default:
                EmptyView()
            }
        }
        .buttonStyle(.borderless)
    }

    private func iconButton(_ icon: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }.help(Text(label)).accessibilityLabel(Text(label))
    }
}

// MARK: - Log (§9)

struct LogPanel: View {
    @ObservedObject var store: LogStore
    @State private var filter: LogFilter = .all
    @State private var autoScroll = true
    @State private var query = ""

    enum LogFilter: String, CaseIterable, Identifiable {
        case all, failures, transfers, connection
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .all: return "log.filter.all"
            case .failures: return "log.filter.failures"
            case .transfers: return "log.filter.transfers"
            case .connection: return "log.filter.connection"
            }
        }
        func matches(_ e: LogEntry) -> Bool {
            switch self {
            case .all: return true
            case .failures: return e.result == .failure || e.result == .warning
            case .transfers:
                switch e.action { case .upload, .download, .transfer, .setTime: return true; default: return false }
            case .connection:
                switch e.action { case .connect, .authenticate, .hostKey, .disconnect: return true; default: return false }
            }
        }
    }

    private var filtered: [LogEntry] {
        store.entries.filter { e in
            filter.matches(e) && (query.isEmpty || e.action.localized.localizedCaseInsensitiveContains(query)
                                  || e.detail.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            let list = filtered
            ScrollViewReader { proxy in
                List(list) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        LogIcon(result: e.result)
                        Text(verbatim: e.timestamp).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Text(verbatim: e.action.localized).foregroundStyle(e.result == .failure ? .red : .primary)
                        if !e.detail.isEmpty {
                            Text(verbatim: LogRedactor.redact(e.detail)).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .textSelection(.enabled)
                    .id(e.id)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: store.entries.count) { _ in
                    if autoScroll, let last = list.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Picker(selection: $filter) {
                    ForEach(LogFilter.allCases) { Text($0.title).tag($0) }
                } label: { EmptyView() }
                .fixedSize()
                TextField(text: $query, prompt: Text("log.search")) { Text("log.search") }
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                Toggle("log.autoScroll", isOn: $autoScroll).toggleStyle(.checkbox)
                Spacer()
                Button("log.copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.text(filtered), forType: .string)
                }
                Button("log.export") { export() }
                Button("log.clear") { store.clear() }
                Button("log.openFolder") { NSWorkspace.shared.open(AppPaths.logsDirectory) }
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "NestaFTPClient-log.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? store.text(filtered).write(to: url, atomically: true, encoding: .utf8)
    }
}
