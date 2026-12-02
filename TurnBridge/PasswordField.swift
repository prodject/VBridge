import SwiftUI
import UIKit

struct PasswordField: View {
    let title: String
    @Binding var text: String
    var showsCopyButton = false
    var isReadOnly = false
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isReadOnly {
                    Text(revealed ? text : String(repeating: "•", count: max(8, text.count)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else if revealed {
                    TextField(title, text: $text)
                } else {
                    SecureField(title, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button {
                revealed.toggle()
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(revealed ? "Hide password" : "Show password")
            if showsCopyButton {
                Button {
                    UIPasteboard.general.string = text
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(text.isEmpty)
                .accessibilityLabel("Copy password")
            }
        }
        .onDisappear { revealed = false }
    }
}
