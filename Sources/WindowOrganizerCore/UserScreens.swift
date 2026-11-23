import Foundation

/// A user-defined layout, independent of a monitor. Array order determines assignment order.
/// IDs and names come from the caller; Core does not generate user-visible labels.
public struct UserScreen: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var arrangement: ScreenArrangement
    public var settings: ArrangeSettings

    public init(id: String, name: String, arrangement: ScreenArrangement, settings: ArrangeSettings = ArrangeSettings()) {
        self.id = id; self.name = name; self.arrangement = arrangement; self.settings = settings
    }
}

/// Structured failures with descriptions from the language catalogue for existing error displays.
public enum UserScreenError: Error, Equatable {
    case invalidIdentity, duplicateID, invalidArrangement, invalidSettings, noScreens, schemaMismatch
}

func validateUserScreens(_ screens: [UserScreen]) throws {
    guard Set(screens.map(\.id)).count == screens.count else { throw UserScreenError.duplicateID }
    for screen in screens {
        guard !screen.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !screen.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw UserScreenError.invalidIdentity }
        let settings = screen.settings
        guard (0...ArrangeSettings.maxGap).contains(settings.gapPoints),
              (settings.manualOrder?.count ?? 0) <= ArrangeSettings.maxManualOrder,
              (settings.manualOrder ?? []).allSatisfy({ !$0.bundleID.isEmpty }) else { throw UserScreenError.invalidSettings }
        switch screen.arrangement.kind {
        case .autoTile: break
        case .zones(let zones):
            guard zones.allSatisfy({ $0.rect.isWithinUnit && $0.members.allSatisfy { !$0.bundleID.isEmpty } }) else {
                throw UserScreenError.invalidArrangement
            }
        case .snapshot(let placements):
            // Keep the source monitor and pixels for the same-monitor shortcut. On another monitor the existing
            // snapshot planner uses the preserved fraction. Match legacy validation, including offscreen fractions.
            guard placements.allSatisfy({ !$0.matcher.bundleID.isEmpty && $0.matcher.order >= 0 &&
                !$0.screenUUID.isEmpty && $0.pixel.isValid && $0.visibleFrame.isValid && $0.fraction.isValid }) else {
                throw UserScreenError.invalidArrangement
            }
        }
    }
}

/// A monitor on a numbered desktop (not a private Space ID).
public struct UserScreenPlace: Hashable, Codable, Sendable {
    public let monitor: String
    public let desktop: Int
    public init(monitor: String, desktop: Int) { self.monitor = monitor; self.desktop = desktop }
}

/// An explicit inventory supplied by an adapter. `unknown` is different from a known empty list.
/// List order is Mission Control order; entries are stable layout desktop numbers, never raw Space IDs.
public enum UserScreenDesktopInventory: Equatable, Sendable {
    case unknown
    case known([Int])

    /// Convert a reported count to numbered desktops. The bound matches the existing layout format (1...1000).
    public static func counted(_ count: Int?) throws -> Self {
        guard let count else { return .unknown }
        guard (0...1000).contains(count) else { throw UserScreenMappingError.invalidDesktops }
        return .known(count == 0 ? [] : Array(1...count))
    }

    fileprivate var numbers: [Int]? {
        if case .known(let numbers) = self { return numbers }
        return nil
    }

    fileprivate func validate() throws {
        if let numbers {
            guard numbers.allSatisfy({ (1...1000).contains($0) }), Set(numbers).count == numbers.count else {
                throw UserScreenMappingError.invalidDesktops
            }
        }
    }
}

public enum UserScreenDesktops: Equatable, Sendable {
    case shared(UserScreenDesktopInventory)
    /// An absent connected monitor is unknown, not zero desktops. Entries for disconnected monitors are ignored.
    case separate([String: UserScreenDesktopInventory])
}

public enum UserScreenMappingError: Error, Equatable {
    case invalidMonitors, unknownMainMonitor, invalidDesktops
}

public struct UserScreenDesktopRequirement: Equatable, Sendable {
    /// nil for shared Spaces; the display UUID for separate Spaces.
    public let monitor: String?
    public let required: Int
    public let available: Int?
    /// nil when availability is unknown; never guessed from another monitor.
    public var missing: Int? { available.map { max(0, required - $0) } }
}

public struct UserScreenAssignment: Equatable, Sendable {
    public let places: [UserScreenPlace: String]
    public let unmanaged: [UserScreenPlace]
    public let unassignedScreenIDs: [String]
    public let requirements: [UserScreenDesktopRequirement]
    public let hasNoMonitors: Bool
}

/// Pure ordering; the adapter supplies the menu-bar display explicitly. nil means no main-display information.
/// Geometry is in the core's top-left coordinates. UUID breaks exact geometric ties for replug stability.
public func orderedUserScreenMonitors(_ monitors: [ScreenInfo], mainMonitorUUID: String?) throws -> [ScreenInfo] {
    guard monitors.allSatisfy({ !$0.uuid.isEmpty && $0.frame.isValid }),
          Set(monitors.map(\.uuid)).count == monitors.count else { throw UserScreenMappingError.invalidMonitors }
    if let mainMonitorUUID, !monitors.contains(where: { $0.uuid == mainMonitorUUID }) {
        throw UserScreenMappingError.unknownMainMonitor
    }
    return monitors.sorted { a, b in
        if (a.uuid == mainMonitorUUID) != (b.uuid == mainMonitorUUID) { return a.uuid == mainMonitorUUID }
        return (a.frame.x, a.frame.y, a.uuid) < (b.frame.x, b.frame.y, b.uuid)
    }
}

/// Monitors first, then each monitor's next desktop. Missing/unknown slots remain holes: later screens do not shift.
/// Does not change layouts or windows. Both Spaces modes are input contracts, not a claim about a working OS adapter.
public func assignUserScreens(_ screens: [UserScreen], monitors: [ScreenInfo], mainMonitorUUID: String?,
                              desktops: UserScreenDesktops) throws -> UserScreenAssignment {
    try validateUserScreens(screens)
    let ordered = try orderedUserScreenMonitors(monitors, mainMonitorUUID: mainMonitorUUID)
    switch desktops {
    case .shared(let inventory): try inventory.validate()
    case .separate(let inventories):
        for monitor in ordered { try inventories[monitor.uuid]?.validate() }
    }
    guard !ordered.isEmpty else {
        return UserScreenAssignment(places: [:], unmanaged: [], unassignedScreenIDs: screens.map(\.id),
                                    requirements: [], hasNoMonitors: true)
    }
    let count = ordered.count
    var inventories: [UserScreenDesktopInventory] = []
    var requirements: [UserScreenDesktopRequirement] = []
    switch desktops {
    case .shared(let inventory):
        inventories = Array(repeating: inventory, count: count)
        requirements = [UserScreenDesktopRequirement(monitor: nil,
            required: screens.count / count + (screens.count % count == 0 ? 0 : 1), available: inventory.numbers?.count)]
    case .separate(let supplied):
        for (index, monitor) in ordered.enumerated() {
            let inventory = supplied[monitor.uuid] ?? .unknown
            inventories.append(inventory)
            requirements.append(UserScreenDesktopRequirement(monitor: monitor.uuid,
                required: screens.count / count + (index < screens.count % count ? 1 : 0), available: inventory.numbers?.count))
        }
    }
    var places: [UserScreenPlace: String] = [:]
    var unassigned: [String] = []
    for (index, screen) in screens.enumerated() {
        let monitorIndex = index % count, desktopIndex = index / count
        if let numbers = inventories[monitorIndex].numbers, desktopIndex < numbers.count {
            places[UserScreenPlace(monitor: ordered[monitorIndex].uuid, desktop: numbers[desktopIndex])] = screen.id
        } else { unassigned.append(screen.id) }
    }
    var unmanaged: [UserScreenPlace] = []
    let depth = inventories.compactMap { $0.numbers?.count }.max() ?? 0
    for desktopIndex in 0..<depth {
        for (index, monitor) in ordered.enumerated() {
            guard let numbers = inventories[index].numbers, desktopIndex < numbers.count else { continue }
            let place = UserScreenPlace(monitor: monitor.uuid, desktop: numbers[desktopIndex])
            if places[place] == nil { unmanaged.append(place) }
        }
    }
    return UserScreenAssignment(places: places, unmanaged: unmanaged, unassignedScreenIDs: unassigned,
                                requirements: requirements, hasNoMonitors: false)
}

extension Layouts {
    /// Off mode has no assignment, even though the saved screen list is retained.
    public func userScreenAssignment(monitors: [ScreenInfo], mainMonitorUUID: String?,
                                     desktops: UserScreenDesktops) throws -> UserScreenAssignment? {
        guard userScreensEnabled else { return nil }
        return try assignUserScreens(screens, monitors: monitors, mainMonitorUUID: mainMonitorUUID, desktops: desktops)
    }
}

public enum UserScreenMigration: Equatable, Sendable {
    case created(Int), alreadyHasScreens, noArrangements
}

public enum UserScreenMigrationError: Error, Equatable {
    case invalidDesktop(String), missingMonitor(String)
}

extension Layouts {
    /// Copy every arranged place in the selected setup, desktops first in numeric order and monitors in mapping order.
    /// The caller supplies stable IDs and localized/user-entered names. Complete monitor metadata is required;
    /// unavailable source monitors and ambiguous legacy desktop keys are refused rather than silently skipped.
    /// Repeated calls keep the user's existing screens (including edits). This never enables the opt-in mode,
    /// removes a setup, changes place settings, or writes a file. Any failure leaves the whole value unchanged.
    @discardableResult
    public mutating func makeScreensFromSetup(_ setup: ScreenSetup, monitors: [ScreenInfo], mainMonitorUUID: String?,
                                              identity: (UserScreenPlace) throws -> (id: String, name: String)) throws -> UserScreenMigration {
        guard screens.isEmpty else { return .alreadyHasScreens }
        try validate()
        let ordered = try orderedUserScreenMonitors(monitors, mainMonitorUUID: mainMonitorUUID)
        let source = setups[setup.key] ?? [:]
        let knownMonitors = Set(ordered.map(\.uuid))
        var desktops: [Int] = []
        for key in source.keys.sorted() {
            guard let number = Int(key), (1...1000).contains(number), String(number) == key else {
                throw UserScreenMigrationError.invalidDesktop(key)
            }
            desktops.append(number)
            for monitor in (source[key] ?? [:]).keys.sorted() where !knownMonitors.contains(monitor) {
                throw UserScreenMigrationError.missingMonitor(monitor)
            }
        }
        var copies: [UserScreen] = []
        for desktop in desktops.sorted() {
            for monitor in ordered {
                guard let arrangement = source[String(desktop)]?[monitor.uuid] else { continue }
                let place = UserScreenPlace(monitor: monitor.uuid, desktop: desktop)
                let label = try identity(place)
                copies.append(UserScreen(id: label.id, name: label.name, arrangement: arrangement,
                                         settings: arrangeSettings(desktop: desktop, screen: monitor.uuid)))
            }
        }
        guard !copies.isEmpty else { return .noArrangements }
        try replaceScreens(copies)
        return .created(copies.count)
    }
}

extension UserScreenError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidIdentity: return Words.raw("screens.error.invalidIdentity")
        case .duplicateID: return Words.raw("screens.error.duplicateID")
        case .invalidArrangement: return Words.raw("screens.error.invalidArrangement")
        case .invalidSettings: return Words.raw("screens.error.invalidSettings")
        case .noScreens: return Words.raw("screens.error.noScreens")
        case .schemaMismatch: return Words.raw("screens.error.schemaMismatch")
        }
    }
}

extension UserScreenMappingError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidMonitors: return Words.raw("screens.error.invalidMonitors")
        case .unknownMainMonitor: return Words.raw("screens.error.unknownMainMonitor")
        case .invalidDesktops: return Words.raw("screens.error.invalidDesktops")
        }
    }
}

extension UserScreenMigrationError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidDesktop(let desktop): return Words.text("screens.error.invalidDesktop", desktop)
        case .missingMonitor(let monitor): return Words.text("screens.error.missingMonitor", monitor)
        }
    }
}
