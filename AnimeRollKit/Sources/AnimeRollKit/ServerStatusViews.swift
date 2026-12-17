import SwiftUI

/// One line under the server address: whether the server answered and what it supports.
public struct ServerStatusLine: View {
    @Environment(AppSession.self) private var session
    public init() {}

    public var body: some View {
        if let st = session.serverStatus {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(st.supportsPasskeys ? "Server found · passkeys available" : "Server found · passkeys not available")
                if st.isReadOnly { Text("· read-only") }
                Spacer(minLength: 0)
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct ReadOnlyAlert: ViewModifier {
    @Environment(AppSession.self) private var session
    func body(content: Content) -> some View {
        content.alert("Read-only account", isPresented: Binding(get: { session.readOnlyError != nil }, set: { if !$0 { session.readOnlyError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(session.readOnlyError ?? "") }
    }
}

public extension View {
    /// Shows the server's message when it refuses a change because the account is read-only.
    func readOnlyAlert() -> some View { modifier(ReadOnlyAlert()) }
}
