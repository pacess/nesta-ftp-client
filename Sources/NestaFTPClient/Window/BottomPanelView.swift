import SwiftUI

/// Collapsible bottom panel holding the transfer queue and the log (§5.4). Empty in Prototype C.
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

            Group {
                switch model.bottomPanelTab {
                case .queue: Text("panel.queue.empty")
                case .log: Text("panel.log.empty")
                }
            }
            .font(.callout)
            .foregroundStyle(Color(nsColor: theme.panelText).opacity(0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Color(nsColor: theme.panelText))
        .background(Color(nsColor: theme.panelBackground))
    }
}
