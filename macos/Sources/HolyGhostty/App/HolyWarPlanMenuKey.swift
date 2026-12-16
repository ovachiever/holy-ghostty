import AppKit

/// Which menu item wears bare ⌘W.
///
/// Ghostty's default `close_surface` binding puts ⌘W on File ▸ Close, and
/// that item stays the route by which the key reaches a sheet, the About
/// window or a stock terminal. In a workspace window with no sheet the key
/// never reaches the menu: the workspace takes it for War Plan
/// (`HolyWorkspaceWindowController.holdsWarPlanKey`).
///
/// While the menu bar is open over such a window, the label moves to
/// View ▸ War Plan, so the menu says what the key does where the reader
/// is. It returns to File ▸ Close when the menu closes. At rest the menu is
/// exactly what the shortcut sync left, which keeps the key's dispatch
/// everywhere else as it was, and the two items never carry it at once.
@MainActor
final class HolyWarPlanMenuKey: NSObject {
    static let shared = HolyWarPlanMenuKey()

    static let keyEquivalent = "w"
    static let modifiers: NSEvent.ModifierFlags = [.command]

    /// True while File ▸ Close has lent its ⌘W to View ▸ War Plan.
    private(set) var closeLentKey = false
    private var isObserving = false

    /// Whether a workspace window owns ⌘W this moment: it is key and no
    /// sheet is attached. A sheet is its own key window, so it reads false.
    var workspaceOwnsKey: @MainActor () -> Bool = {
        guard let window = NSApp.keyWindow as? HolyWorkspaceWindow else { return false }
        return window.attachedSheet == nil
    }

    func observeMenuTracking() {
        guard !isObserving else { return }
        isObserving = true
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(menuDidBeginTracking(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification, object: nil
        )
    }

    // AppKit posts both on the main thread, before the menu bar draws an
    // item and after it has put the last one away.
    @objc private func menuDidBeginTracking(_ notification: Notification) {
        guard let menu = NSApp.mainMenu, notification.object as? NSMenu === menu else { return }
        present(in: menu, workspaceOwnsKey: workspaceOwnsKey())
    }

    @objc private func menuDidEndTracking(_ notification: Notification) {
        guard let menu = NSApp.mainMenu, notification.object as? NSMenu === menu else { return }
        present(in: menu, workspaceOwnsKey: false)
    }

    /// Put the label on the item the key will reach. Safe to call again
    /// with the same answer; a menu without a War Plan item is left alone.
    func present(in menu: NSMenu, workspaceOwnsKey: Bool) {
        guard let warPlan = Self.item(
            in: menu, action: #selector(HolyWorkspaceWindowController.toggleWarPlan(_:))
        ) else { return }
        let close = Self.item(in: menu, action: #selector(AppDelegate.close(_:)))
        if workspaceOwnsKey {
            if let close, Self.carriesKey(close) {
                close.keyEquivalent = ""
                closeLentKey = true
            }
            warPlan.keyEquivalent = Self.keyEquivalent
            warPlan.keyEquivalentModifierMask = Self.modifiers
        } else {
            warPlan.keyEquivalent = ""
            // A shortcut sync that ran while the menu was open has already
            // given File ▸ Close whatever the configuration now says.
            if closeLentKey, let close, close.keyEquivalent.isEmpty {
                close.keyEquivalent = Self.keyEquivalent
                close.keyEquivalentModifierMask = Self.modifiers
            }
            closeLentKey = false
        }
    }

    static func carriesKey(_ item: NSMenuItem) -> Bool {
        // An uppercase equivalent is the shifted chord, which is not this key.
        item.keyEquivalent == keyEquivalent
            && item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers
    }

    /// The first item wired to `action`, searching submenus in menu order.
    static func item(in menu: NSMenu, action: Selector) -> NSMenuItem? {
        for item in menu.items {
            if item.action == action { return item }
            if let submenu = item.submenu, let found = Self.item(in: submenu, action: action) {
                return found
            }
        }
        return nil
    }
}
