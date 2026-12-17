import SwiftUI

/// Dropdown listing the servers saved on this device: pick one to switch to it, or add another.
/// `label` is the tappable face of the menu.
public struct ServerSwitcher<Face: View>: View {
    @Environment(AppSession.self) private var session
    private let label: () -> Face

    public init(@ViewBuilder label: @escaping () -> Face) { self.label = label }

    public var body: some View {
        if session.servers.isEmpty && session.isLoggedIn == false { EmptyView() } else {
            Menu {
                ForEach(session.servers) { server in
                    Button {
                        Task { await session.switchServer(to: server.id) }
                    } label: {
                        if server.id == session.activeServerID { Label(server.title, systemImage: "checkmark") } else { Text(server.title) }
                    }
                }
                Divider()
                Button { session.beginAddingServer() } label: { Label("Add server…", systemImage: "plus") }
                if let id = session.activeServerID {
                    Button(role: .destructive) { session.removeServer(id) } label: { Label("Forget this server", systemImage: "trash") }
                }
            } label: { label() }
        }
    }
}
