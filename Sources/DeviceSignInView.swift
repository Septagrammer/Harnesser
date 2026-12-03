import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
enum SignInCodeClipboard {
    static func copy(_ code: String, to pasteboard: UIPasteboard = .general) {
        // Device codes are short lived and must not sync through Universal Clipboard.
        pasteboard.setItems([[UTType.utf8PlainText.identifier: code]], options: [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(600)
        ])
    }
}

struct DeviceSignInView: View {
    let code: String?
    let url: URL?
    @State private var copiedCode: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let code, !code.isEmpty {
                Text("Sign-in code").font(.subheadline).foregroundStyle(.secondary)
                Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
                    .accessibilityIdentifier("sign-in-code")
                Button {
                    SignInCodeClipboard.copy(code)
                    copiedCode = code
                } label: {
                    Label(copiedCode == code ? "Copied" : "Copy code",
                          systemImage: copiedCode == code ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered).tint(.primary)
                .accessibilityIdentifier("copy-sign-in-code")
            }
            if let url {
                Link(destination: url) {
                    Label("Open sign-in page", systemImage: "arrow.up.right.square")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(HarnesserPrimaryButtonStyle())
                .accessibilityIdentifier("open-sign-in-page")
                Text("Copy the code, open the page, and paste it to sign in to ChatGPT.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: code) { _, _ in copiedCode = nil }
    }
}
