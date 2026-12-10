import Foundation

/// The size data of one of the app's own windows, read from words.json (D-4694): code holds the window key only.
public struct WindowSize: Equatable, Sendable {
    public var width: Double, height: Double, minWidth: Double, minHeight: Double
    public init(width: Double, height: Double, minWidth: Double, minHeight: Double) {
        self.width = width; self.height = height; self.minWidth = minWidth; self.minHeight = minHeight
    }
    /// The keys window.<name>.width/.height/.minWidth/.minHeight. The key is built, so the literal-key scan cannot see
    /// it; the window-frame checks hold every window's four keys instead.
    public static func named(_ name: String) -> WindowSize {
        let prefix = "window." + name + "."
        let key = { (part: String) in Words.number(prefix + part) }
        return WindowSize(width: key("width"), height: key("height"), minWidth: key("minWidth"), minHeight: key("minHeight"))
    }
}

/// Where one of the app's own windows opens: the remembered frame when its screen is still there, kept wholly on that
/// screen and never below the minimum; otherwise the default size centred on the main screen. Pure, so any one
/// coordinate system works as long as the screens and the saved frame share it.
public enum WindowFrame {
    /// The frame to show and the minimum, capped to the screen so a small screen can still hold the whole window.
    public struct Fit: Equatable, Sendable { public var frame: Frame; public var minWidth: Double; public var minHeight: Double }

    /// `visible` holds each screen's usable area, the main screen first; `size` is in the same units as the frames.
    public static func fit(saved: Frame?, size: WindowSize, visible: [Frame]) -> Fit {
        let minimum = (width: size.minWidth, height: size.minHeight)
        guard let main = visible.first(where: \.isValid) else {
            return Fit(frame: Frame(x: 0, y: 0, width: size.width, height: size.height), minWidth: size.minWidth, minHeight: size.minHeight)
        }
        func overlap(_ a: Frame, _ b: Frame) -> Double {
            max(0, min(a.x + a.width, b.x + b.width) - max(a.x, b.x)) * max(0, min(a.y + a.height, b.y + b.height) - max(a.y, b.y))
        }
        if let saved, saved.isValid,
           let screen = visible.filter(\.isValid).max(by: { overlap(saved, $0) < overlap(saved, $1) }), overlap(saved, screen) > 0 {
            let low = (width: min(minimum.width, screen.width), height: min(minimum.height, screen.height))
            let sized = Frame(x: saved.x, y: saved.y, width: max(saved.width, low.width), height: max(saved.height, low.height))
            return Fit(frame: sized.contained(in: screen), minWidth: low.width, minHeight: low.height)
        }
        let low = (width: min(minimum.width, main.width), height: min(minimum.height, main.height))
        let w = min(max(size.width, low.width), main.width), h = min(max(size.height, low.height), main.height)
        return Fit(frame: Frame(x: main.x + (main.width - w) / 2, y: main.y + (main.height - h) / 2, width: w, height: h),
                   minWidth: low.width, minHeight: low.height)
    }
}

/// The remembered frames of the app's own windows, one JSON file in the app's state folder (stateDirectory), never in
/// a defaults domain. The file name is the data key file.windowFrames in words.json.
public struct WindowFrameStore: Sendable {
    public let file: URL
    public init(directory: URL) { file = directory.appendingPathComponent(Words.raw("file.windowFrames")) }

    /// Every saved frame by window key, or nil when the file is missing or cannot be read as frames.
    public func load() -> [String: Frame]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([String: Frame].self, from: data)
    }

    public func frame(_ name: String) -> Frame? { load()?[name].flatMap { $0.isValid ? $0 : nil } }

    /// Writes the whole file again, atomically; a missing or broken file is replaced by one holding this frame.
    public func set(_ name: String, _ frame: Frame) throws {
        var frames = load() ?? [:]
        frames[name] = frame
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(frames).write(to: file, options: .atomic)
    }
}
