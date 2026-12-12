import Cocoa
import Combine
import SwiftUI

/// Owns the menu bar icon and the panel (popover) it opens.
final class StatusItemController: NSObject {

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var stateObserver: AnyCancellable?

    init(addDrive: @escaping () -> Void, openSettings: @escaping (Share.ID?) -> Void,
         openFolderSettings: @escaping (LinkedFolder.ID) -> Void) {
        super.init()

        let actions = PanelActions(
            addDrive: { [weak self] in self?.closePanel(); addDrive() },
            openSettings: { [weak self] id in self?.closePanel(); openSettings(id) },
            openFolderSettings: { [weak self] id in self?.closePanel(); openFolderSettings(id) },
            quit: { NSApp.terminate(nil) }
        )
        let hosting = NSHostingController(rootView: MenuPanelView(
            manager: .shared, store: .shared, actions: actions))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .transient

        if let button = statusItem.button {
            button.action = #selector(togglePanel(_:))
            button.target = self

            // Folders dragged from Finder onto the icon become drives.
            let dropView = StatusItemDropView(frame: button.bounds)
            dropView.autoresizingMask = [.width, .height]
            dropView.onDrop = { [weak self] urls in self?.handleDrop(urls) ?? false }
            button.addSubview(dropView)
        }
        updateIcon()
        stateObserver = ConnectionManager.shared.$states
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
    }

    @objc private func togglePanel(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = statusItem.button else { return }
        ConnectionManager.shared.refresh()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func closePanel() {
        popover.performClose(nil)
    }

    /// One-colour version of the app icon (drive inside the keep-connected
    /// arrows); a dot badge when a drive needs attention. Template images, so
    /// macOS tints them for light/dark menu bars.
    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let needsAttention = ConnectionManager.shared.states.values.contains { $0.needsAttention }
        let image = NSImage(named: needsAttention ? "MenuBarIconAlert" : "MenuBarIcon")
            ?? NSImage(systemSymbolName: "externaldrive", accessibilityDescription: "ShareMount")
        image?.isTemplate = true
        image?.size = NSSize(width: 18, height: 18)
        image?.accessibilityDescription = needsAttention
            ? "ShareMount, a drive needs attention" : "ShareMount"
        button.image = image
        button.toolTip = needsAttention ? "ShareMount — a drive needs attention" : "ShareMount"
    }

    // MARK: Drag & drop

    /// Folders dropped on the menu bar icon become shares. Success is shown as
    /// a brief title next to the icon; problems get an alert.
    private func handleDrop(_ urls: [URL]) -> Bool {
        let outcomes = ShareImporter.importDropped(urls)
        let added = outcomes.compactMap { outcome -> Share? in
            if case .added(let s) = outcome { return s } else { return nil }
        }
        if added.count == outcomes.count, let button = statusItem.button {
            button.title = " Added \(added.count == 1 ? "“\(added[0].displayName)”" : "\(added.count) shares")"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { button.title = "" }
            ConnectionManager.shared.refresh()
        } else {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "ShareMount"
                alert.informativeText = ShareImporter.message(for: outcomes)
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
        return !added.isEmpty || outcomes.contains { if case .duplicate = $0 { return true } else { return false } }
    }
}
