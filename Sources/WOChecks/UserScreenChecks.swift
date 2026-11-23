import Foundation
import WindowOrganizerCore

private let screenJSON = #"{"id":"work","name":"Work","arrangement":{"kind":"autoTile"},"settings":{"gap":17,"keepLive":false,"sortByName":true,"autoArrange":true}}"#
private func screenFile(_ screens: String = screenJSON, enabled: Bool = false, schema: Int = 4) -> Data {
    Data("{\"schema\":\(schema),\"setups\":{},\"screens\":[\(screens)],\"userScreensEnabled\":\(enabled)}".utf8)
}
private func screenObject(_ layouts: Layouts) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(layouts)) as! [String: Any]
}
private func screenTemp(_ body: (LayoutStore) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(LayoutStore(directory: directory))
}
private func rejectsScreens(_ data: Data) throws {
    do { _ = try LayoutStore.decode(data); throw CheckFailure(description: "accepted invalid user screens") }
    catch is CheckFailure { throw CheckFailure(description: "accepted invalid user screens") }
    catch { }
}

let userScreenChecks: [(String, @Sendable () throws -> Void)] = [
    ("user screens: schema 4 preserves opt-in data and settings while disabled", {
        let layouts = try LayoutStore.decode(screenFile())
        let object = try screenObject(layouts)
        try expectEqual(object["schema"] as? Int, 4)
        try expectEqual(object["userScreensEnabled"] as? Bool, false)
        let screens = object["screens"] as? [[String: Any]]
        try expectEqual(screens?.first?["id"] as? String, "work")
        try expectEqual((screens?.first?["settings"] as? [String: Any])?["gap"] as? Int, 17)
        try expectEqual(try LayoutStore.decode(JSONEncoder().encode(layouts)), layouts)
    }),
    ("user screens: old JSON stays off and emits no screen keys", {
        for schema in 1...3 {
            let data = Data("{\"schema\":\(schema),\"setups\":{\"S\":{\"1\":{\"S\":{\"kind\":\"autoTile\"}}}}}".utf8)
            let layouts = try LayoutStore.decode(data)
            let object = try screenObject(layouts)
            try expectEqual(object["schema"] as? Int, 2)
            try expect(object["screens"] == nil && object["userScreensEnabled"] == nil, "new keys in legacy JSON")
            try expectEqual(try LayoutStore.decode(JSONEncoder().encode(layouts)), layouts)
        }
    }),
    ("user screens: schema 4 save and backup round-trip in temporary JSON files", {
        try screenTemp { store in
            let off = try LayoutStore.decode(screenFile())
            let on = try LayoutStore.decode(screenFile(enabled: true))
            try store.save(off); try store.save(on)
            try expectEqual(try store.load(), on)
            try expectEqual(try LayoutStore.decode(Data(contentsOf: store.previous)), off)
            try store.restorePrevious()
            try expectEqual(try store.load(), off)
        }
    }),
    ("user screens: duplicates invalid payloads and disguised older schemas are rejected", {
        try rejectsScreens(screenFile(screenJSON + "," + screenJSON))
        try rejectsScreens(screenFile(screenJSON.replacingOccurrences(of: "\"work\"", with: "\"\"")))
        try rejectsScreens(screenFile(screenJSON.replacingOccurrences(of: "\"gap\":17", with: "\"gap\":-1")))
        try rejectsScreens(screenFile(schema: 2))
        try rejectsScreens(screenFile("", enabled: true))
    }),
    ("user screens: future JSON load save and recovery refuse without touching bytes", {
        try screenTemp { store in
            try store.save(Layouts()); try store.save(Layouts())
            let future = screenFile(schema: 5)
            try future.write(to: store.file)
            let backup = try Data(contentsOf: store.previous)
            for operation in [{ _ = try store.load() }, { try store.save(Layouts()) }, { try store.restorePrevious() }] {
                do { try operation(); throw CheckFailure(description: "accepted future schema") }
                catch let error as LayoutStoreError { try expectEqual(error, .newerSchema(5)) }
                try expectEqual(try Data(contentsOf: store.file), future)
                try expectEqual(try Data(contentsOf: store.previous), backup)
            }
        }
    }),
]

let userScreenMutationChecks: [(String, @Sendable () throws -> Void)] = [
    ("user screens: toggle and removal retain legacy data and use conditional schema", {
        var layouts = try LayoutStore.decode(Data(#"{"schema":2,"setups":{"S":{"1":{"S":{"kind":"autoTile"}}}},"arrange":{"1":{"S":{"gap":7}}}}"#.utf8))
        let original = layouts
        let screen = UserScreen(id: "s", name: "Custom", arrangement: ScreenArrangement(kind: .autoTile))
        try layouts.replaceScreens([screen])
        try expect(!layouts.userScreensEnabled, "replacement opted in")
        try layouts.setUserScreensEnabled(true); try layouts.setUserScreensEnabled(false)
        try expectEqual(layouts.screens, [screen])
        try expectEqual(layouts.setups, original.setups); try expectEqual(layouts.arrange, original.arrange)
        try expectEqual(try screenObject(layouts)["schema"] as? Int, 4)
        try layouts.setUserScreensEnabled(true); try layouts.replaceScreens([])
        try expectEqual(layouts, original)
        try expectEqual(try screenObject(layouts)["schema"] as? Int, 2)
        do { try layouts.setUserScreensEnabled(true); throw CheckFailure(description: "enabled empty mode") }
        catch let error as UserScreenError { try expectEqual(error, .noScreens) }
    }),
    ("user screens: replacements validate atomically including geometry and settings", {
        var layouts = try LayoutStore.decode(screenFile(enabled: true))
        let original = layouts
        var bad = original.screens[0]
        bad.arrangement = ScreenArrangement(kind: .zones([Zone(rect: UnitRect(x: 0, y: 0, width: 2, height: 1), members: [])]))
        do { try layouts.replaceScreens([bad]); throw CheckFailure(description: "accepted bad zone") }
        catch let error as UserScreenError { try expectEqual(error, .invalidArrangement) }
        try expectEqual(layouts, original)
        bad = original.screens[0]; bad.settings.manualOrder = [Matcher(bundleID: "")]
        do { try layouts.replaceScreens([bad]); throw CheckFailure(description: "accepted bad manual order") }
        catch let error as UserScreenError { try expectEqual(error, .invalidSettings) }
        try expectEqual(layouts, original)
        do { try layouts.replaceScreens(original.screens + original.screens); throw CheckFailure(description: "accepted duplicate") }
        catch let error as UserScreenError { try expectEqual(error, .duplicateID) }
        try expectEqual(layouts, original)
    }),
    ("user screens: legacy schema 2 bytes and group-only schema 3 stay stable", {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = Data(#"{"arrange":{"1":{"S":{"autoArrange":true,"gap":8,"sortByName":true}}},"rules":[{"area":{"height":1,"width":1,"x":0,"y":0},"bundleID":"app","desktop":1,"screen":"S"}],"schema":2,"setups":{"S":{"1":{"S":{"kind":"autoTile"}}}}}"#.utf8)
        var layouts = try LayoutStore.decode(bytes)
        try expectEqual(try encoder.encode(layouts), bytes)
        layouts.setGroup(WindowGroup(id: "g", name: "Group", members: [ZoneMember(bundleID: "app")]))
        try expectEqual(try screenObject(layouts)["schema"] as? Int, 3)
        let groups = layouts.groups
        try layouts.replaceScreens([UserScreen(id: "s", name: "S", arrangement: ScreenArrangement(kind: .autoTile))])
        try expectEqual(try screenObject(layouts)["schema"] as? Int, 4)
        try layouts.replaceScreens([])
        try expectEqual(try screenObject(layouts)["schema"] as? Int, 3)
        try expectEqual(layouts.groups, groups)
    }),
]

private func userMonitor(_ id: String, x: Double = 0, y: Double = 0) -> ScreenInfo {
    let frame = Frame(x: x, y: y, width: 1000, height: 800)
    return ScreenInfo(uuid: id, name: id, frame: frame, visibleFrame: frame)
}
private func userScreens(_ count: Int) -> [UserScreen] {
    (0..<count).map { UserScreen(id: "s\($0 + 1)", name: "Screen \($0 + 1)", arrangement: ScreenArrangement(kind: .autoTile)) }
}
private func userPlace(_ monitor: String, _ desktop: Int) -> UserScreenPlace { UserScreenPlace(monitor: monitor, desktop: desktop) }
private func screenMapping(_ count: Int, _ monitors: [ScreenInfo], main: String? = nil,
                           desktops: UserScreenDesktops = .shared(.known([1, 2, 3]))) throws -> UserScreenAssignment {
    try assignUserScreens(userScreens(count), monitors: monitors, mainMonitorUUID: main, desktops: desktops)
}

let userScreenAssignmentChecks: [(String, @Sendable () throws -> Void)] = [
    ("user screens mapping: one two three monitors and fewer equal more screens", {
        let all = [userMonitor("A"), userMonitor("B", x: 1000), userMonitor("C", x: 2000)]
        for monitorCount in 1...3 {
            let monitors = Array(all.prefix(monitorCount))
            for screenCount in 0...(monitorCount * 3 + 2) {
                let result = try screenMapping(screenCount, monitors)
                let assigned = min(screenCount, monitorCount * 3)
                try expectEqual(result.places.count, assigned)
                for index in 0..<assigned {
                    try expectEqual(result.places[userPlace(monitors[index % monitorCount].uuid, index / monitorCount + 1)], "s\(index + 1)")
                }
                try expectEqual(result.unmanaged.count, monitorCount * 3 - assigned)
                try expectEqual(result.unassignedScreenIDs, userScreens(screenCount).dropFirst(assigned).map(\.id))
                try expectEqual(result.requirements.first?.missing, max(0, (screenCount + monitorCount - 1) / monitorCount - 3))
                try expect(!result.hasNoMonitors, "monitors reported missing")
            }
        }
    }),
    ("user screens mapping: main then x y UUID ordering is stable across replug", {
        let a = userMonitor("A", x: -1000, y: 20), b = userMonitor("B", x: -1000, y: -20)
        let c = userMonitor("C", x: 1000), d = userMonitor("D", x: -1000, y: -20)
        let input = [a, d, c, b]
        try expectEqual(try orderedUserScreenMonitors(input, mainMonitorUUID: "C").map(\.uuid), ["C", "B", "D", "A"])
        let expected = try screenMapping(8, input, main: "C")
        for reordered in [Array(input.reversed()), [b, a, d, c], [c, d, a, b]] {
            try expectEqual(try screenMapping(8, reordered, main: "C"), expected)
        }
        _ = try screenMapping(8, [c], main: "C")
        try expectEqual(try screenMapping(8, input, main: "C"), expected)
    }),
    ("user screens mapping: zero monitors leaves every screen unassigned", {
        let result = try screenMapping(3, [])
        try expect(result.hasNoMonitors, "zero monitors was not explicit")
        try expectEqual(result.places, [:]); try expectEqual(result.unmanaged, [])
        try expectEqual(result.requirements, []); try expectEqual(result.unassignedScreenIDs, ["s1", "s2", "s3"])
    }),
    ("user screens mapping: missing shared desktops never invented; surplus places unmanaged", {
        let monitors = [userMonitor("A"), userMonitor("B", x: 1000), userMonitor("C", x: 2000)]
        let result = try screenMapping(7, monitors, desktops: .shared(.known([1])))
        try expectEqual(result.places, [userPlace("A", 1): "s1", userPlace("B", 1): "s2", userPlace("C", 1): "s3"])
        try expectEqual(result.requirements.first?.required, 3)
        try expectEqual(result.requirements.first?.missing, 2)
        try expectEqual(result.unassignedScreenIDs, ["s4", "s5", "s6", "s7"])
        let extra = try screenMapping(1, monitors, desktops: .shared(.known([1, 2])))
        try expectEqual(extra.unmanaged, [userPlace("B", 1), userPlace("C", 1), userPlace("A", 2), userPlace("B", 2), userPlace("C", 2)])
        try expectEqual(extra.places, [userPlace("A", 1): "s1"])
    }),
    ("user screens mapping: separate desktop lists use their own order and keep missing slots", {
        let result = try screenMapping(6, [userMonitor("B", x: 1), userMonitor("A")],
            desktops: .separate(["A": .known([3, 1, 2]), "B": .known([8])]))
        try expectEqual(result.places, [userPlace("A", 3): "s1", userPlace("B", 8): "s2", userPlace("A", 1): "s3", userPlace("A", 2): "s5"])
        try expectEqual(result.unassignedScreenIDs, ["s4", "s6"])
        try expectEqual(result.requirements.map(\.monitor), ["A", "B"])
        try expectEqual(result.requirements.map(\.missing), [0, 2])
        try expectEqual(result.requirements.map(\.required), [3, 3])
    }),
    ("user screens mapping: unknown shared and missing separate inventories stay explicit", {
        let monitors = [userMonitor("A"), userMonitor("B", x: 1)]
        let shared = try screenMapping(3, monitors, desktops: .shared(.unknown))
        try expectEqual(shared.places, [:]); try expectEqual(shared.unmanaged, [])
        try expectEqual(shared.requirements.first?.required, 2)
        try expect(shared.requirements.first?.available == nil && shared.requirements.first?.missing == nil, "guessed shared count")
        let separate = try screenMapping(3, monitors, desktops: .separate(["B": .known([4, 5])]))
        try expectEqual(separate.places, [userPlace("B", 4): "s2"])
        try expectEqual(separate.unmanaged, [userPlace("B", 5)])
        try expectEqual(separate.unassignedScreenIDs, ["s1", "s3"])
        try expectEqual(separate.requirements.map(\.missing), [nil, 0])
        try expectEqual(separate.requirements.map(\.required), [2, 1])
    }),
    ("user screens mapping: negative unknown and zero counts differ", {
        try expectEqual(try UserScreenDesktopInventory.counted(nil), .unknown)
        try expectEqual(try UserScreenDesktopInventory.counted(0), .known([]))
        try expectEqual(try UserScreenDesktopInventory.counted(3), .known([1, 2, 3]))
        for count in [-1, Int.min, 1001, Int.max] {
            do { _ = try UserScreenDesktopInventory.counted(count); throw CheckFailure(description: "accepted invalid count") }
            catch let error as UserScreenMappingError { try expectEqual(error, .invalidDesktops) }
        }
        let result = try screenMapping(2, [userMonitor("A")], desktops: .shared(.known([])))
        try expectEqual(result.requirements.first?.missing, 2)
        try expectEqual(result.unassignedScreenIDs, ["s1", "s2"])
    }),
    ("user screens mapping: malformed inventories duplicate identities and invalid geometry fail", {
        for numbers in [[1, 1], [0], [-2], [1001]] {
            do { _ = try screenMapping(1, [userMonitor("A")], desktops: .shared(.known(numbers))); throw CheckFailure(description: "accepted bad desktops") }
            catch let error as UserScreenMappingError { try expectEqual(error, .invalidDesktops) }
        }
        var bad = userMonitor("bad"); bad.frame.x = .nan
        for monitors in [[userMonitor("A"), userMonitor("A")], [userMonitor("")], [bad]] {
            do { _ = try screenMapping(1, monitors); throw CheckFailure(description: "accepted bad monitors") }
            catch let error as UserScreenMappingError { try expectEqual(error, .invalidMonitors) }
        }
        do { _ = try screenMapping(1, [userMonitor("A")], main: "absent"); throw CheckFailure(description: "guessed main") }
        catch let error as UserScreenMappingError { try expectEqual(error, .unknownMainMonitor) }
        do {
            _ = try assignUserScreens(userScreens(1) + userScreens(1), monitors: [userMonitor("A")], mainMonitorUUID: nil, desktops: .shared(.known([1])))
            throw CheckFailure(description: "duplicate user IDs accepted")
        } catch let error as UserScreenError { try expectEqual(error, .duplicateID) }
    }),
    ("user screens mapping: disabled layouts are inert and mapping never changes them", {
        var layouts = try LayoutStore.decode(screenFile())
        let off = layouts
        try expect(try layouts.userScreenAssignment(monitors: [userMonitor("A")], mainMonitorUUID: nil, desktops: .shared(.known([1]))) == nil, "off mode assigned")
        try layouts.setUserScreensEnabled(true)
        let on = layouts
        let result = try layouts.userScreenAssignment(monitors: [userMonitor("A")], mainMonitorUUID: nil, desktops: .shared(.known([1])))
        try expectEqual(result?.places, [userPlace("A", 1): "work"])
        try expectEqual(layouts, on)
        try layouts.setUserScreensEnabled(false); try expectEqual(layouts, off)
    }),
]

private func userScreenMigrationFixture() -> (Layouts, ScreenSetup, [ScreenInfo]) {
    let monitors = [userMonitor("A", x: -1000), userMonitor("B", x: 1000)]
    let setup = ScreenSetup(screens: monitors)
    var layouts = Layouts()
    let zone = ScreenArrangement(kind: .zones([Zone(rect: UnitRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6), members: [ZoneMember(bundleID: "mail", titlePattern: "Inbox*")])]))
    let snapshot = ScreenArrangement(kind: .snapshot([Placement(matcher: Matcher(bundleID: "editor", titlePattern: "Notes*", seenTitle: "Notes", order: 2),
        fraction: UnitRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75), pixel: Frame(x: -750, y: 100, width: 500, height: 600),
        screenUUID: "A", visibleFrame: monitors[0].visibleFrame)]))
    layouts.set(zone, setup: setup, desktop: 1, screen: "B")
    layouts.set(snapshot, setup: setup, desktop: 1, screen: "A")
    layouts.set(ScreenArrangement(kind: .autoTile), setup: setup, desktop: 2, screen: "A")
    layouts.set(zone, setup: setup, desktop: 10, screen: "B")
    layouts.set(zone, setup: ScreenSetup(screens: [monitors[0]]), desktop: 4, screen: "A")
    layouts.setArrangeSettings(ArrangeSettings(gap: 17, keepLive: false, pushBackOnTop: true, correctResize: false,
        sortByName: true, autoArrange: true, manualOrder: [Matcher(bundleID: "editor", titlePattern: "Notes*", order: 2)]), desktop: 1, screen: "A")
    layouts.setArrangeSettings(ArrangeSettings(gap: 9, sortByName: false, autoArrange: false), desktop: 1, screen: "B")
    layouts.setRule(AppRule(bundleID: "mail", desktop: 1, screen: "B", area: AppRule.full))
    layouts.setGroup(WindowGroup(id: "g", name: "Work", members: [ZoneMember(bundleID: "mail")], screen: "B", desktops: [1]))
    return (layouts, setup, monitors)
}
private func migratedIdentity(_ place: UserScreenPlace) -> (id: String, name: String) {
    ("\(place.monitor):\(place.desktop)", "Custom \(place.monitor) \(place.desktop)")
}

let userScreenMigrationChecks: [(String, @Sendable () throws -> Void)] = [
    ("user screens migration: copies every kind in numeric desktop and main monitor order", {
        let (source, setup, monitors) = userScreenMigrationFixture()
        var layouts = source
        try expectEqual(try layouts.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: "B", identity: migratedIdentity), .created(4))
        try expectEqual(layouts.screens.map(\.id), ["B:1", "A:1", "A:2", "B:10"])
        try expectEqual(layouts.screens.map(\.name), ["Custom B 1", "Custom A 1", "Custom A 2", "Custom B 10"])
        let places = [userPlace("B", 1), userPlace("A", 1), userPlace("A", 2), userPlace("B", 10)]
        for (screen, place) in zip(layouts.screens, places) {
            try expectEqual(screen.arrangement, source.arrangement(setup: setup, desktop: place.desktop, screen: place.monitor))
            try expectEqual(screen.settings, source.arrangeSettings(desktop: place.desktop, screen: place.monitor))
        }
        try expectEqual(layouts.setups, source.setups); try expectEqual(layouts.arrange, source.arrange)
        try expectEqual(layouts.rules, source.rules); try expectEqual(layouts.groups, source.groups)
        try expect(!layouts.userScreensEnabled, "migration opted in")
        try layouts.setUserScreensEnabled(true); try layouts.setUserScreensEnabled(false)
        try expectEqual(layouts.setups, source.setups); try expectEqual(layouts.arrange, source.arrange)
        try expectEqual(try LayoutStore.decode(JSONEncoder().encode(layouts)), layouts)
    }),
    ("user screens migration: repeated after reload keeps edits IDs order and source bytes", {
        try screenTemp { store in
            let (source, setup, monitors) = userScreenMigrationFixture()
            try store.save(source)
            let bytes = try Data(contentsOf: store.file)
            var layouts = try store.load()
            _ = try layouts.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: "B", identity: migratedIdentity)
            try expectEqual(try Data(contentsOf: store.file), bytes)
            var screens = layouts.screens
            try expectEqual(screens.count, 4)
            screens.reverse(); screens[0].name = "Renamed"; screens[0].settings.gap = 22
            try layouts.replaceScreens(screens); try layouts.setUserScreensEnabled(true)
            try store.save(layouts)
            try expectEqual(try Data(contentsOf: store.previous), bytes)
            var reloaded = try store.load()
            let before = reloaded
            try expectEqual(try reloaded.makeScreensFromSetup(setup, monitors: Array(monitors.reversed()), mainMonitorUUID: "B", identity: { _ in
                throw CheckFailure(description: "repeat regenerated identity")
            }), .alreadyHasScreens)
            try expectEqual(reloaded, before)
            try reloaded.setUserScreensEnabled(false)
            try expectEqual(try reloaded.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: "B", identity: migratedIdentity), .alreadyHasScreens)
            try expectEqual(reloaded.screens, screens)
            try expectEqual(reloaded.setups, source.setups); try expectEqual(reloaded.arrange, source.arrange)
        }
    }),
    ("user screens migration: duplicate identities and identity errors roll back the entire value", {
        let (source, setup, monitors) = userScreenMigrationFixture()
        var layouts = source
        do {
            _ = try layouts.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: nil, identity: { _ in ("duplicate", "Custom") })
            throw CheckFailure(description: "accepted duplicate IDs")
        } catch let error as UserScreenError { try expectEqual(error, .duplicateID) }
        try expectEqual(layouts, source)
        enum Injected: Error { case failure }
        do {
            _ = try layouts.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: nil, identity: { place in
                if place.desktop == 2 { throw Injected.failure }; return migratedIdentity(place)
            })
            throw CheckFailure(description: "ignored identity failure")
        } catch Injected.failure { }
        try expectEqual(layouts, source)
    }),
    ("user screens migration: missing monitor or noncanonical desktop refuses without partial copy", {
        let (source, setup, monitors) = userScreenMigrationFixture()
        var layouts = source
        do {
            _ = try layouts.makeScreensFromSetup(setup, monitors: [monitors[0]], mainMonitorUUID: nil, identity: migratedIdentity)
            throw CheckFailure(description: "silently skipped missing monitor")
        } catch let error as UserScreenMigrationError { try expectEqual(error, .missingMonitor("B")) }
        try expectEqual(layouts, source)
        for desktop in ["0", "01"] {
            var malformed = source
            malformed.setups[setup.key]?[desktop] = ["A": ScreenArrangement(kind: .autoTile)]
            let before = malformed
            do {
                _ = try malformed.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: nil, identity: migratedIdentity)
                throw CheckFailure(description: "guessed desktop")
            } catch let error as UserScreenMigrationError { try expectEqual(error, .invalidDesktop(desktop)) }
            try expectEqual(malformed, before)
        }
    }),
    ("user screens migration: empty setup stays off and reordered monitor inputs give identical results", {
        var empty = Layouts()
        try expectEqual(try empty.makeScreensFromSetup(ScreenSetup(screens: []), monitors: [], mainMonitorUUID: nil, identity: migratedIdentity), .noArrangements)
        try expectEqual(empty, Layouts())
        let (source, setup, monitors) = userScreenMigrationFixture()
        var a = source, b = source
        _ = try a.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: "B", identity: migratedIdentity)
        _ = try b.makeScreensFromSetup(setup, monitors: Array(monitors.reversed()), mainMonitorUUID: "B", identity: migratedIdentity)
        try expectEqual(a, b)
    }),
    ("user screens migration: snapshot keeps exact pixels on source and fractions on another monitor", {
        let (source, setup, monitors) = userScreenMigrationFixture()
        var layouts = source
        _ = try layouts.makeScreensFromSetup(setup, monitors: monitors, mainMonitorUUID: "B", identity: migratedIdentity)
        guard let snapshot = layouts.screens.first(where: { $0.id == "A:1" })?.arrangement else {
            throw CheckFailure(description: "snapshot was not migrated")
        }
        let window = WindowInfo(windowID: 1, bundleID: "editor", title: "Notes", frame: Frame(x: 0, y: 0, width: 100, height: 100), screenUUID: "A", order: 2)
        let exact = planSnapshot(snapshot, windows: [window], screen: monitors[0])
        try expectEqual(exact.moves.first?.to, Frame(x: -750, y: 100, width: 500, height: 600))
        var other = userMonitor("C", x: 2000)
        other.visibleFrame = Frame(x: 2000, y: 40, width: 2000, height: 1000)
        let mapped = planSnapshot(snapshot, windows: [window], screen: other)
        try expectEqual(mapped.moves.first?.to, Frame(x: 2500, y: 165, width: 1000, height: 750))
    }),
]

let userScreenDiagnosticChecks: [(String, @Sendable () throws -> Void)] = [
    ("user screens words: every new diagnostic is read from language data", {
        let cases: [(any Error, String)] = [
            (UserScreenError.invalidIdentity, "screens.error.invalidIdentity"),
            (UserScreenError.duplicateID, "screens.error.duplicateID"),
            (UserScreenError.invalidArrangement, "screens.error.invalidArrangement"),
            (UserScreenError.invalidSettings, "screens.error.invalidSettings"),
            (UserScreenError.noScreens, "screens.error.noScreens"),
            (UserScreenError.schemaMismatch, "screens.error.schemaMismatch"),
            (UserScreenMappingError.invalidMonitors, "screens.error.invalidMonitors"),
            (UserScreenMappingError.unknownMainMonitor, "screens.error.unknownMainMonitor"),
            (UserScreenMappingError.invalidDesktops, "screens.error.invalidDesktops"),
        ]
        for (error, key) in cases {
            try expect(Words.has(key), "missing language key: \(key)")
            try expectEqual(String(describing: error), Words.raw(key))
        }
        for (error, key, argument) in [
            (UserScreenMigrationError.invalidDesktop("01"), "screens.error.invalidDesktop", "01"),
            (UserScreenMigrationError.missingMonitor("Display % A"), "screens.error.missingMonitor", "Display % A")
        ] {
            try expect(Words.has(key), "missing language key: \(key)")
            try expectEqual(String(describing: error), Words.text(key, argument))
            try expect(String(describing: error).contains(argument), "lost diagnostic context")
        }
    }),
]
