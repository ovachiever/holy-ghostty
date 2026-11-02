import Foundation

extension HolySSHPanePool {
    static let shared = HolySSHPanePool { route, identity, viewer in
        try await HolyHostLinkHostsAdapter.routes.inspectViewer(route: route, identity: identity, viewer: viewer)
    }
}
