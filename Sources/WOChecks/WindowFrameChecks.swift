import Foundation
import WindowOrganizerCore

// The app's own windows open where they were left, on a screen that is still there, wholly on it, never below the minimum.

private let main = Frame(x: 0, y: 0, width: 1440, height: 875)
private let side = Frame(x: 1440, y: 100, width: 1920, height: 1055)
private let size = WindowSize(width: 600, height: 400, minWidth: 300, minHeight: 200)

let windowFrameChecks: [(String, @Sendable () throws -> Void)] = [
    ("window frame: nothing saved opens the default size centred on the main screen", {
        let fit = WindowFrame.fit(saved: nil, size: size, visible: [main, side])
        try expectEqual(fit.frame, Frame(x: 420, y: 237.5, width: 600, height: 400))
        try expectEqual(fit.minWidth, 300); try expectEqual(fit.minHeight, 200)
    }),
    ("window frame: a saved frame on a second screen that is still there stays there", {
        let saved = Frame(x: 2000, y: 300, width: 700, height: 500)
        try expectEqual(WindowFrame.fit(saved: saved, size: size, visible: [main, side]).frame, saved)
    }),
    ("window frame: a saved frame on a screen that is gone opens on the main screen", {
        let saved = Frame(x: 2000, y: 300, width: 700, height: 500)
        let fit = WindowFrame.fit(saved: saved, size: size, visible: [main])
        try expectEqual(fit.frame, Frame(x: 420, y: 237.5, width: 600, height: 400))
        try expect(fit.frame.isInside(main), "\(fit.frame) is not on the main screen")
    }),
    ("window frame: a frame partly off its screen is moved back wholly onto it", {
        let fit = WindowFrame.fit(saved: Frame(x: 1000, y: 700, width: 500, height: 300), size: size, visible: [main, side])
        try expectEqual(fit.frame, Frame(x: 940, y: 575, width: 500, height: 300))
    }),
    ("window frame: a frame across two screens stays on the one it covers most", {
        let fit = WindowFrame.fit(saved: Frame(x: 1300, y: 200, width: 600, height: 400), size: size, visible: [main, side])
        try expectEqual(fit.frame, Frame(x: 1440, y: 200, width: 600, height: 400))
    }),
    ("window frame: a saved frame below the minimum grows to it, a larger one shrinks to the screen", {
        try expectEqual(WindowFrame.fit(saved: Frame(x: 10, y: 10, width: 100, height: 50), size: size, visible: [main]).frame,
                        Frame(x: 10, y: 10, width: 300, height: 200))
        try expectEqual(WindowFrame.fit(saved: Frame(x: 10, y: 10, width: 3000, height: 2000), size: size, visible: [main]).frame, main)
    }),
    ("window frame: on a screen smaller than the minimum the minimum is capped so the window still fits", {
        let small = Frame(x: 0, y: 0, width: 250, height: 150)
        let fit = WindowFrame.fit(saved: nil, size: size, visible: [small])
        try expectEqual(fit.frame, small); try expectEqual(fit.minWidth, 250); try expectEqual(fit.minHeight, 150)
    }),
    ("window frame: an invalid saved frame is ignored", {
        let fit = WindowFrame.fit(saved: Frame(x: .nan, y: 0, width: 10, height: 10), size: size, visible: [main])
        try expectEqual(fit.frame, Frame(x: 420, y: 237.5, width: 600, height: 400))
    }),
    ("window sizes: every own window has its four sizes in words.json, the minimum no larger than the default", {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let call = try NSRegularExpression(pattern: #"(?:WindowPlace\.show\([^\n]*name:|WindowSize\.named\()\s*"([^"]+)""#)
        var names = Set<String>()
        for case let url as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" && !url.path.contains("/WOChecks/") {
            let code = try String(contentsOf: url, encoding: .utf8)
            for m in call.matches(in: code, range: NSRange(code.startIndex..., in: code)) { names.insert(String(code[Range(m.range(at: 1), in: code)!])) }
        }
        try expectEqual(names, ["settings", "main", "advanced", "groups"])
        for name in names.sorted() {
            for part in ["width", "height", "minWidth", "minHeight"] { try expect(Words.has("window.\(name).\(part)"), "window.\(name).\(part) missing") }
            let s = WindowSize.named(name)
            try expect(s.minWidth > 0 && s.minHeight > 0 && s.minWidth <= s.width && s.minHeight <= s.height, "\(name): \(s)")
        }
    }),
    ("window frames file: a frame saved for one window reads back for it, the others stay, nothing for an unknown window", {
        let dir = try frameFolder(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WindowFrameStore(directory: dir), a = Frame(x: 7, y: 9, width: 480, height: 260), b = Frame(x: 100, y: 50, width: 900, height: 700)
        try expect(store.load() == nil, "a missing file reads as nothing saved")
        try store.set("settings", a); try store.set("main", b); try store.set("settings", b)
        try expectEqual(WindowFrameStore(directory: dir).frame("settings"), b)
        try expectEqual(WindowFrameStore(directory: dir).frame("main"), b)
        try expectEqual(WindowFrameStore(directory: dir).frame("groups"), nil)
    }),
    ("window frames file: a broken file reads as nothing saved, and the next save replaces it whole", {
        let dir = try frameFolder(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WindowFrameStore(directory: dir)
        try Data("{\"settings\": \"not a frame\"".utf8).write(to: store.file)
        try expect(store.load() == nil, "a broken file was read"); try expectEqual(store.frame("settings"), nil)
        let a = Frame(x: 7, y: 9, width: 480, height: 260)
        try store.set("settings", a)
        try expectEqual(store.load(), ["settings": a])
        try expectEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["window-frames.json"])
    }),
    ("window frames file: an invalid saved frame is not handed out", {
        let dir = try frameFolder(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WindowFrameStore(directory: dir)
        try store.set("settings", Frame(x: 0, y: 0, width: -5, height: 10))
        try expectEqual(store.frame("settings"), nil)
    }),
    ("window frames file: the name comes from words.json, and the windows code keeps frames out of defaults", {
        try expectEqual(Words.raw("file.windowFrames"), "window-frames.json")
        try expectEqual(WindowFrameStore(directory: URL(fileURLWithPath: "/x")).file.path, "/x/window-frames.json")
        try expect(Words.has("log.windowFramesUnread"), "log.windowFramesUnread missing")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let place = try String(contentsOf: sources.appendingPathComponent("WindowOrganizer/WindowPlace.swift"), encoding: .utf8)
        for word in ["UserDefaults", "Preferences.defaults", "setFrameAutosaveName", "window-frames.json"] {
            try expect(!place.contains(word), "WindowPlace.swift holds \(word)")
        }
        let core = try String(contentsOf: sources.appendingPathComponent("WindowOrganizerCore/WindowFrame.swift"), encoding: .utf8)
        try expect(!core.contains("window-frames.json"), "the file name is written in Swift")
        let smoke = try String(contentsOf: sources.appendingPathComponent("WindowOrganizer/UISmoke.swift"), encoding: .utf8)
        try expect(!smoke.contains("wo.smoke.run."), "the run-wide defaults suite is back in UISmoke")
    }),
    ("ui smoke waits: no fixed pause, every wait is tried and ends on a condition, the deadline is data", {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let smoke = try String(contentsOf: sources.appendingPathComponent("WindowOrganizer/UISmoke.swift"), encoding: .utf8)
        for word in ["spin()", "addingTimeInterval(0.4)", "try? wait(", "try! wait("] { try expect(!smoke.contains(word), "UISmoke.swift holds \(word)") }
        let waits = smoke.components(separatedBy: "wait(\"").count - 1, tried = smoke.components(separatedBy: "try wait(\"").count - 1
        try expectEqual(waits, 7); try expectEqual(tried, waits)
        try expect(Words.number("check.waitSeconds") > 0, "check.waitSeconds is not a positive number")
    }),
]

private func frameFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wo-frames-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
