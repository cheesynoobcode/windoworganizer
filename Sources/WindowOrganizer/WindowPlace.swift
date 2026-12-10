import AppKit
import WindowOrganizerCore

/// Opens one of the app's own windows where the user left it (WindowFrame.fit) and remembers its frame in the
/// window-frames file of the app's state folder (WindowFrameStore) after a move, a resize or a close. Sizes come from words.json.
@MainActor
final class WindowPlace {
    private static var watched: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    private static var loggedUnread = false
    /// The state folder of layouts.json, so WO_STATE_DIR moves the frames with the layouts.
    static func store() -> WindowFrameStore {
        WindowFrameStore(directory: stateDirectory(environment: ProcessInfo.processInfo.environment,
                                                   home: FileManager.default.homeDirectoryForCurrentUser))
    }

    /// The saved frame is read before the window is moved, so the move this makes can never overwrite it.
    static func show(_ window: NSWindow, name: String, contentHeight: Double? = nil) {
        let store = store(), frames = store.load()
        if frames == nil, !loggedUnread {
            loggedUnread = true
            FileHandle.standardError.write(Data((Words.text("log.windowFramesUnread", store.file.path) + "\n").utf8))
        }
        let saved = frames?[name].flatMap { $0.isValid ? $0 : nil }
        let data = WindowSize.named(name)
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: data.width, height: contentHeight ?? data.height))
        let low = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: data.minWidth, height: data.minHeight))
        let screens = NSScreen.screens.map { s in Frame(x: s.visibleFrame.minX, y: s.visibleFrame.minY, width: s.visibleFrame.width, height: s.visibleFrame.height) }
        let fit = WindowFrame.fit(saved: saved, size: WindowSize(width: size.width, height: size.height, minWidth: low.width, minHeight: low.height), visible: screens)
        window.minSize = NSSize(width: fit.minWidth, height: fit.minHeight)
        window.setFrame(fit.frame.rect, display: true)
        watch(window, name: name)
        window.makeKeyAndOrderFront(nil)
    }

    private static func watch(_ window: NSWindow, name: String) {
        guard watched[ObjectIdentifier(window)] == nil else { return }
        let names: [Notification.Name] = [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification, NSWindow.willCloseNotification]
        watched[ObjectIdentifier(window)] = names.map { n in
            NotificationCenter.default.addObserver(forName: n, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated { if let window { save(window, name: name) } }
            }
        }
    }

    /// Only a window on screen is saved: a frame set while it is hidden is the app's, not the user's.
    static func save(_ window: NSWindow, name: String) {
        guard window.isVisible else { return }
        let f = window.frame
        try? store().set(name, Frame(x: f.minX, y: f.minY, width: f.width, height: f.height))
    }
}

extension WindowPlace {
    /// Puts `content` (pinned on every side) into a scroll view that fills the window and scrolls when the window is
    /// smaller than the content, instead of clipping it. The content takes the full height while there is room.
    static func scrolling(_ content: NSView, horizontal: Bool = false) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = horizontal
        scroll.autohidesScrollers = true; scroll.drawsBackground = false
        let doc = TopDocumentView(); scroll.documentView = doc; doc.addSubview(content)
        doc.translatesAutoresizingMaskIntoConstraints = false; content.translatesAutoresizingMaskIntoConstraints = false
        let fill = doc.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor); fill.priority = .init(240)
        let width = horizontal ? doc.widthAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.widthAnchor)
                               : doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        let fillWidth = doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor); fillWidth.priority = .init(240)
        NSLayoutConstraint.activate([width, fillWidth, fill, doc.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),
            content.leadingAnchor.constraint(equalTo: doc.leadingAnchor), content.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            content.topAnchor.constraint(equalTo: doc.topAnchor), content.bottomAnchor.constraint(equalTo: doc.bottomAnchor)])
        return scroll
    }
}
