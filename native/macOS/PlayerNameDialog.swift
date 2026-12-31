import AppKit
import MangekyouCore
import SwiftUI

struct FifthNameDialog: View {
    let request: ScriptMachine.TextInputRequest
    let respond: (String, Bool) -> Void
    @State private var text: String
    @FocusState private var editing: Bool

    init(request: ScriptMachine.TextInputRequest, respond: @escaping (String, Bool) -> Void) {
        self.request = request
        self.respond = respond
        _text = State(initialValue: request.initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title = request.title, !title.isEmpty { Text(title).font(.headline) }
            Text(request.prompt)
            TextField("", text: $text)
                .accessibilityLabel(request.prompt)
                .focused($editing)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                if let cancel = request.cancelLabel {
                    Button(cancel) { respond(text, false) }.keyboardShortcut(.cancelAction)
                }
                Button(request.confirmLabel) { respond(text, true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.contains(where: { $0.isNewline || $0 == "\0" }) || text.utf8.count > 8192)
            }
        }
        .padding(22)
        .frame(width: 395)
        .onAppear { editing = true }
        .interactiveDismissDisabled()
    }
}
