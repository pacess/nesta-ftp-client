import AppKit
import NestaCore
import SwiftUI

/// §3.6: first connection shows the fingerprint; a changed key shows a strong warning.
struct HostKeySheet: View {
    let status: HostKeyStatus
    @ObservedObject var session: ConnectionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch status {
            case .changed(let info, let previous):
                Label("hostkey.changed.title", systemImage: "exclamationmark.octagon.fill")
                    .font(.title3.bold())
                    .foregroundStyle(.red)
                Text("hostkey.changed.message \(info.host)")
                    .fixedSize(horizontal: false, vertical: true)
                fingerprint(String(localized: "hostkey.previous"), previous)
                fingerprint(String(localized: "hostkey.new \(info.keyType)"), info.fingerprint)
            case .new(let info):
                Label("hostkey.new.title", systemImage: "key.fill").font(.title3.bold())
                Text("hostkey.new.message \(info.host) \(String(info.port))")
                    .fixedSize(horizontal: false, vertical: true)
                fingerprint(info.keyType, info.fingerprint)
            case .known:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel) { session.answerHostKey(false) }
                    .keyboardShortcut(.cancelAction)
                if case .changed = status {
                    Button("hostkey.acceptChanged", role: .destructive) { session.answerHostKey(true) }
                } else {
                    Button("hostkey.trust") { session.answerHostKey(true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func fingerprint(_ label: String, _ fp: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: fp).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
    }
}

/// keyboard-interactive prompt (§3.3). Server text is shown verbatim, never translated.
struct AuthPromptSheet: View {
    let request: AuthUIRequest
    @ObservedObject var session: ConnectionSession
    let profileName: String
    @State private var answers: [String]
    @FocusState private var focused: Int?

    init(request: AuthUIRequest, session: ConnectionSession, profileName: String) {
        self.request = request
        self.session = session
        self.profileName = profileName
        _answers = State(initialValue: Array(repeating: "", count: request.promptIndices.count))
    }

    private var title: LocalizedStringKey {
        switch request.kind {
        case .totp: return "auth.title.totp"
        case .interactiveMenu: return "auth.title.menu"
        case .password: return "auth.title.password"
        case .generic: return "auth.title.generic"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: request.kind == .interactiveMenu ? "iphone.radiowaves.left.and.right" : "lock.shield")
                .font(.title3.bold())
            Text(verbatim: profileName).font(.callout).foregroundStyle(.secondary)

            if !request.round.name.isEmpty {
                Text(verbatim: request.round.name).font(.headline)
            }
            if !request.round.instruction.isEmpty {
                serverText(request.round.instruction)
            }
            ForEach(Array(request.promptIndices.enumerated()), id: \.offset) { k, idx in
                let prompt = request.round.prompts[idx]
                VStack(alignment: .leading, spacing: 6) {
                    serverText(prompt.text)
                    field(k, echo: prompt.echo)
                }
            }
            if request.kind == .interactiveMenu {
                HStack(spacing: 8) {
                    Text("auth.menu.quick").font(.caption).foregroundStyle(.secondary)
                    ForEach(["1", "2", "3"], id: \.self) { n in
                        Button(n) { answers[0] = n; submit() }
                            .accessibilityLabel(Text("auth.menu.option \(n)"))
                    }
                }
                Text("auth.menu.passcodeHint").font(.caption).foregroundStyle(.secondary)
            }
            if let hint = request.hint {
                Label(hint, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel) { session.submitAuth(nil) }.keyboardShortcut(.cancelAction)
                Button("auth.submit") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(answers.contains { $0.isEmpty } && request.kind != .generic)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { focused = 0 }
    }

    private func serverText(_ s: String) -> some View {
        ScrollView {
            Text(verbatim: s)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func field(_ k: Int, echo: Bool) -> some View {
        let binding = Binding<String>(
            get: { answers[k] },
            set: { v in answers[k] = request.kind == .totp ? String(v.filter { $0.isNumber }.prefix(10)) : v })
        if request.kind == .totp {
            TextField("auth.totp.placeholder", text: binding)
                .font(.system(.title3, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: k)
                .onSubmit(submit)
        } else if echo && request.kind != .password {
            TextField("", text: binding).textFieldStyle(.roundedBorder).focused($focused, equals: k).onSubmit(submit)
        } else {
            SecureField("", text: binding).textFieldStyle(.roundedBorder).focused($focused, equals: k).onSubmit(submit)
        }
    }

    private func submit() {
        var out = answers
        if request.kind == .totp { out = out.map { $0.filter { !$0.isWhitespace } } }
        session.submitAuth(out)
    }
}

/// "Waiting for verification…" while e.g. a Duo push is pending (§3.3). Cancellable, with timeout.
struct WaitingOverlay: View {
    @ObservedObject var session: ConnectionSession

    var body: some View {
        if let w = session.waiting {
            TimelineView(.periodic(from: w.since, by: 1)) { ctx in
                let left = max(0, w.timeout - Int(ctx.date.timeIntervalSince(w.since)))
                VStack(spacing: 10) {
                    ProgressView()
                    Text("auth.waiting").font(.headline)
                    Text("auth.waiting.remaining \(left)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    Button("common.cancel") { session.cancelConnect() }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(radius: 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
