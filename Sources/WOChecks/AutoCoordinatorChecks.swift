import Foundation
import WindowOrganizerCore

private let keyA = AutoKey(desktop: 1, screen: "MBP")
private let keyB = AutoKey(desktop: 1, screen: "DELL")
private let keyA2 = AutoKey(desktop: 2, screen: "MBP")

private func autoEnvironment() -> AutoEnvironment {
    let screens = [laptop, dell]
    var layouts = Layouts()
    for key in [keyA, keyB, keyA2] {
        layouts.set(ScreenArrangement(kind: .autoTile), setup: ScreenSetup(screens: screens), desktop: key.desktop, screen: key.screen)
        layouts.setArrangeSettings(ArrangeSettings(autoArrange: true), desktop: key.desktop, screen: key.screen)
    }
    let context = WorkspaceContext(screens: screens, counts: ["MBP": 2, "DELL": 1], desktops: ["MBP": 1, "DELL": 1],
        identities: [DisplaySpaces(display: "MBP", current: 11, spaces: [11, 12]), DisplaySpaces(display: "DELL", current: 21, spaces: [21])])
    return AutoEnvironment(context: context, layouts: layouts)
}

private func autoWindows(_ ids: [Int], screen: String = "MBP") -> [WindowInfo] {
    ids.map { WindowInfo(windowID: $0, bundleID: "synthetic.\($0)", title: "", frame: Frame(x: 30, y: 40, width: 80, height: 90), screenUUID: screen, order: $0) }
}

private func intent(_ decisions: [AutoDecision], file: StaticString = #fileID, line: UInt = #line) throws -> AutoIntent {
    guard decisions.count == 1, case .arrange(let value) = decisions[0] else {
        throw CheckFailure(description: "\(file):\(line): expected one arrangement, got \(decisions)")
    }
    return value
}

private func issued(_ c: inout AutoCoordinator, _ e: AutoEnvironment, key: AutoKey = keyA, at: Double = 0,
                    windows: [WindowInfo] = autoWindows([1])) throws -> AutoIntent {
    try expectEqual(c.receive(.opened, on: key, at: at, environment: e), .auto)
    return try intent(c.advance(to: at + 0.5, environment: e, windows: windows))
}

let autoCoordinatorChecks: [(String, @Sendable () throws -> Void)] = [
    ("auto coordinator: invalid planned frames are retryable and never emitted", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        let place = Placement(matcher: Matcher(bundleID: "synthetic.1"), fraction: UnitRect(x: 0, y: 0, width: 1, height: 1),
                              pixel: Frame(x: 100, y: 100, width: -20, height: 30), screenUUID: "MBP", visibleFrame: laptop.visibleFrame)
        e.layouts.set(ScreenArrangement(kind: .snapshot([place])), setup: ScreenSetup(screens: e.context.screens), desktop: 1, screen: "MBP")
        for time in [0.0, 1.0] {
            _ = c.receive(.opened, on: keyA, at: time, environment: e)
            try expectEqual(c.advance(to: time + 0.5, environment: e, windows: autoWindows([1])), [.skipped(keyA, .invalidPlan)])
        }
    }),
    ("auto coordinator: cancelled attempt returning to old IDs still retries", {
        var c = AutoCoordinator(); let e = autoEnvironment()
        let first = try issued(&c, e)
        try expect(c.complete(first, outcome: .applied, environment: e), "first set accepted")
        let more = try issued(&c, e, at: 1, windows: autoWindows([1, 2]))
        try expect(!c.complete(more, outcome: .cancelled, environment: e), "partial attempt not accepted")
        _ = try issued(&c, e, at: 2)
    }),
    ("auto coordinator: five opens debounce once at 500 ms after the last event", {
        var c = AutoCoordinator(); let e = autoEnvironment()
        for time in [0.0, 0.1, 0.2, 0.3, 0.4] {
            try expectEqual(c.receive(.opened, on: keyA, at: time, environment: e), .auto)
            try expect(c.advance(to: time, environment: e, windows: autoWindows([1])).isEmpty, "early flush")
        }
        try expectEqual(c.nextDeadline, 0.9)
        try expect(c.advance(to: 0.899, environment: e, windows: autoWindows([1, 2, 3, 4, 5])).isEmpty, "debounce shortened")
        let work = try intent(c.advance(to: 0.9, environment: e, windows: autoWindows([1, 2, 3, 4, 5])))
        try expectEqual(Set(work.plan.moves.map(\.windowID)), [1, 2, 3, 4, 5])
        try expectEqual(work.plan, planAuto(e.layouts, windows: autoWindows([1, 2, 3, 4, 5]), screens: e.context.screens,
                                           desktops: e.context.desktops, screen: keyA.screen)!)
        try expect(c.advance(to: 1.5, environment: e, windows: []).isEmpty, "duplicate emission")
        try expect(c.nextDeadline == nil, "timer drained")
    }),
    ("auto coordinator: sustained burst flushes at 2 s and starts a new cap", {
        var c = AutoCoordinator(); let e = autoEnvironment()
        for time in [0.0, 0.4, 0.8, 1.2, 1.6, 1.99] { _ = c.receive(.opened, on: keyA, at: time, environment: e) }
        try expectEqual(c.nextDeadline, 2)
        try expect(c.advance(to: 1.999, environment: e, windows: autoWindows([1])).isEmpty, "early cap")
        _ = try intent(c.advance(to: 2, environment: e, windows: autoWindows([1])))
        _ = c.receive(.closed, on: keyA, at: 2.1, environment: e)
        try expectEqual(c.nextDeadline, 2.6)
        _ = try intent(c.advance(to: 2.6, environment: e, windows: []))
    }),
    ("auto coordinator: successful set suppresses own moves; a close changes the set", {
        var c = AutoCoordinator(); let e = autoEnvironment()
        let first = try issued(&c, e, windows: autoWindows([1, 2]))
        try expect(c.complete(first, outcome: .applied, environment: e), "success accepted")
        _ = c.receive(.opened, on: keyA, at: 1, environment: e)
        try expectEqual(c.advance(to: 1.5, environment: e, windows: autoWindows([2, 1])), [.skipped(keyA, .unchanged)])
        _ = c.receive(.closed, on: keyA, at: 2, environment: e)
        let closed = try intent(c.advance(to: 2.5, environment: e, windows: autoWindows([1])))
        try expectEqual(closed.ids, [1])
        try expect(c.complete(closed, outcome: .applied, environment: e), "close accepted")
        _ = c.receive(.closed, on: keyA, at: 3, environment: e)
        let empty = try intent(c.advance(to: 3.5, environment: e, windows: []))
        try expect(empty.plan.moves.isEmpty, "last close needs no moves")
        try expect(c.complete(empty, outcome: .applied, environment: e), "valid empty arrangement accepted")
    }),
    ("auto coordinator: Pause cancels timers and prevents new routing", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        _ = c.receive(.opened, on: keyA, at: 0, environment: e)
        e.paused = true
        try expect(c.advance(to: 0.5, environment: e, windows: autoWindows([1])).isEmpty, "Pause cancelled timer")
        try expectEqual(c.receive(.opened, on: keyA, at: 1, environment: e), .ignored(.paused))
        e.paused = false
        try expect(c.advance(to: 2, environment: e, windows: autoWindows([1])).isEmpty, "resume revived timer")
        _ = try issued(&c, e, at: 3)
    }),
    ("auto coordinator: generation rejects an emitted intent after Pause and resume", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        let old = try issued(&c, e)
        e.paused = true; c.update(e)
        e.paused = false; c.update(e)
        try expect(!c.isCurrent(old, environment: e), "old generation must never move")
        try expect(!c.complete(old, outcome: .applied, environment: e), "stale success must not poison set guard")
        _ = try issued(&c, e, at: 1)
    }),
    ("auto coordinator: desktop identity, screen geometry and preferences cancel pending work", {
        for change in 0..<4 {
            var c = AutoCoordinator(); var e = autoEnvironment()
            _ = c.receive(.opened, on: keyA, at: 0, environment: e)
            switch change {
            case 0: e.context.desktops["MBP"] = 2
            case 1: e.context.identities = [DisplaySpaces(display: "MBP", current: 99, spaces: [99, 12])]
            case 2: e.context.screens[0].visibleFrame.width -= 1
            default: e.preferencesRevision += 1
            }
            try expect(c.advance(to: 0.5, environment: e, windows: autoWindows([1])).isEmpty, "changed context flushed old work")
            try expect(c.nextDeadline == nil, "cancelled deadline retained")
        }
    }),
    ("auto coordinator: current guards reject emitted work before adapter moves", {
        for change in 0..<6 {
            var c = AutoCoordinator(); var e = autoEnvironment()
            let work = try issued(&c, e)
            switch change {
            case 0: e.paused = true
            case 1: e.hasDraft = true
            case 2: e.trusted = false
            case 3: e.context.desktops["MBP"] = 2
            case 4: e.preferencesRevision += 1
            default: e.layouts.setArrangeSettings(ArrangeSettings(), desktop: 1, screen: "MBP")
            }
            try expect(!c.isCurrent(work, environment: e), "obsolete work passed before-move guard")
            try expect(!c.complete(work, outcome: .applied, environment: e), "obsolete work recorded")
        }
    }),
    ("auto coordinator: two screens and two desktops have isolated deadlines and sets", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        _ = c.receive(.opened, on: keyA, at: 0, environment: e)
        _ = c.receive(.opened, on: keyB, at: 0.25, environment: e)
        let windows = autoWindows([1]) + autoWindows([2], screen: "DELL")
        let a = try intent(c.advance(to: 0.5, environment: e, windows: windows))
        try expectEqual(a.key, keyA); try expectEqual(a.ids, [1])
        try expectEqual(a.plan.moves.map(\.windowID), [1])
        try expect(c.complete(a, outcome: .applied, environment: e), "A accepted")
        let b = try intent(c.advance(to: 0.75, environment: e, windows: windows))
        try expectEqual(b.key, keyB); try expectEqual(b.ids, [2])
        try expectEqual(b.plan.moves.map(\.windowID), [2])
        try expect(c.complete(b, outcome: .applied, environment: e), "B accepted")
        let original = e
        e.context.desktops["MBP"] = 2
        e.context.identities[0] = DisplaySpaces(display: "MBP", current: 12, spaces: [11, 12])
        let a2 = try issued(&c, e, key: keyA2, at: 1)
        try expect(c.complete(a2, outcome: .applied, environment: e), "same IDs on desktop 2 need own arrangement")
        e = original
        _ = c.receive(.opened, on: keyA, at: 2, environment: e)
        try expectEqual(c.advance(to: 2.5, environment: e, windows: windows), [.skipped(keyA, .unchanged)])
    }),
    ("auto coordinator: draft skip is retryable with the same IDs", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        _ = c.receive(.opened, on: keyA, at: 0, environment: e)
        e.hasDraft = true
        try expect(c.advance(to: 0.5, environment: e, windows: autoWindows([1])).isEmpty, "draft must cancel")
        try expectEqual(c.receive(.opened, on: keyA, at: 1, environment: e), .ignored(.draft))
        e.hasDraft = false
        let retry = try issued(&c, e, at: 2)
        try expect(c.complete(retry, outcome: .applied, environment: e), "draft did not record IDs")
    }),
    ("auto coordinator: nil layout and unsuccessful adapter results never record IDs", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        e.layouts = Layouts()
        e.layouts.setArrangeSettings(ArrangeSettings(autoArrange: true), desktop: 1, screen: "MBP")
        _ = c.receive(.opened, on: keyA, at: 0, environment: e)
        try expectEqual(c.advance(to: 0.5, environment: e, windows: autoWindows([1])), [.skipped(keyA, .noLayout)])
        _ = c.receive(.opened, on: keyA, at: 1, environment: e)
        try expectEqual(c.advance(to: 1.5, environment: e, windows: autoWindows([1])), [.skipped(keyA, .noLayout)])
        e = autoEnvironment()
        for (index, outcome) in [AutoCompletion.skipped, .failed, .cancelled].enumerated() {
            let work = try issued(&c, e, at: Double(index + 2))
            try expect(!c.complete(work, outcome: outcome, environment: e), "unsuccessful attempt accepted")
            try expect(!c.isCurrent(work, environment: e), "completed attempt is one-shot")
        }
        let retry = try issued(&c, e, at: 6)
        try expect(c.complete(retry, outcome: .applied, environment: e), "eventual success")
        try expect(!c.complete(retry, outcome: .applied, environment: e), "duplicate completion")
    }),
    ("auto coordinator: new event invalidates in-flight work only on its own key", {
        var c = AutoCoordinator(); let e = autoEnvironment()
        let a = try issued(&c, e)
        let b = try issued(&c, e, key: keyB, at: 1, windows: autoWindows([2], screen: "DELL"))
        _ = c.receive(.closed, on: keyA, at: 2, environment: e)
        try expect(!c.isCurrent(a, environment: e), "old set superseded")
        try expect(c.isCurrent(b, environment: e), "other screen stays valid")
        let next = try intent(c.advance(to: 2.5, environment: e, windows: []))
        try expect(!c.complete(a, outcome: .applied, environment: e), "old completion must not remove newer work")
        try expect(c.isCurrent(next, environment: e), "new intent retained")
    }),
    ("auto coordinator: routing is exclusive even when normal new-window preference is off", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        for placeNew in [false, true] {
            e.placeNewWindows = placeNew
            try expectEqual(c.receive(.opened, on: keyA, at: 0, environment: e), .auto)
            e.layouts.setArrangeSettings(ArrangeSettings(), desktop: 1, screen: "DELL")
            try expectEqual(c.receive(.opened, on: keyB, at: 0, environment: e), placeNew ? .placeNewWindow : .ignored(.disabled))
            try expectEqual(c.receive(.closed, on: keyB, at: 0, environment: e), .ignored(.disabled))
        }
    }),
    ("auto coordinator: unknown desktop, fullscreen, untrusted and absent screen are quiet", {
        for change in 0..<5 {
            var c = AutoCoordinator(); var e = autoEnvironment()
            switch change {
            case 0: e.context.desktops["MBP"] = nil
            case 1: e.context.identities = []
            case 2: e.trusted = false
            case 3: e.context.screens = [dell]
            default: e.context.desktops["MBP"] = 0
            }
            let expected: AutoSkipReason = change == 2 ? .untrusted : .contextChanged
            try expectEqual(c.receive(.opened, on: keyA, at: 0, environment: e), .ignored(expected))
            try expect(c.advance(to: 1, environment: e, windows: autoWindows([1])).isEmpty, "unsafe context emitted")
        }
    }),
    ("auto coordinator: switching Auto off then on forgets successful set", {
        var c = AutoCoordinator(); var e = autoEnvironment()
        let first = try issued(&c, e)
        try expect(c.complete(first, outcome: .applied, environment: e), "first success")
        e.layouts.setArrangeSettings(ArrangeSettings(), desktop: 1, screen: "MBP"); c.update(e)
        e.layouts.setArrangeSettings(ArrangeSettings(autoArrange: true), desktop: 1, screen: "MBP"); c.update(e)
        _ = try issued(&c, e, at: 1)
    }),
]
