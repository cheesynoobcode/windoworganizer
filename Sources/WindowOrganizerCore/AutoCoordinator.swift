import Foundation

/// The persistent Auto set guard uses a separate key for every desktop/screen pair.
public struct AutoKey: Hashable, Sendable {
    public let desktop: Int
    public let screen: String

    public init(desktop: Int, screen: String) { self.desktop = desktop; self.screen = screen }
    fileprivate var stateKey: String { AutoState.key(desktop: desktop, screen: screen) }
}

/// Values supplied by the adapter, never fetched from the OS by this coordinator.
/// Report every transition with update(), including an away-and-back context change. Bump preferencesRevision
/// for preferences not represented here. A guarded window listing must belong to this exact context.
public struct AutoEnvironment: Equatable, Sendable {
    public var context: WorkspaceContext
    public var layouts: Layouts
    public var paused: Bool
    public var hasDraft: Bool
    public var trusted: Bool
    public var placeNewWindows: Bool
    public var preferencesRevision: UInt64

    public init(context: WorkspaceContext, layouts: Layouts, paused: Bool = false, hasDraft: Bool = false,
                trusted: Bool = true, placeNewWindows: Bool = true, preferencesRevision: UInt64 = 0) {
        self.context = context; self.layouts = layouts; self.paused = paused; self.hasDraft = hasDraft
        self.trusted = trusted; self.placeNewWindows = placeNewWindows; self.preferencesRevision = preferencesRevision
    }
}

public enum AutoEvent: Sendable { case opened, closed }

/// Semantic outcomes only. The eventual UI adapter supplies localized text from the language catalogue.
public enum AutoSkipReason: Equatable, Sendable {
    case paused, draft, untrusted, contextChanged, disabled, noLayout, unchanged, invalidPlan
}

/// Exactly one route for a created window. A skipped Auto request must not fall back to placeNewWindow.
public enum AutoRoute: Equatable, Sendable {
    case auto
    case placeNewWindow
    case ignored(AutoSkipReason)
}

/// Immutable work issued by one coordinator. Adapters must call isCurrent before *each* move, then complete.
/// This is an intent, not proof that any windows moved. Do not share intents between coordinator instances.
public struct AutoIntent: Equatable, Sendable {
    public let key: AutoKey
    public let ids: Set<Int>
    public let plan: Plan
    fileprivate let generation: UInt64
    fileprivate let sequence: UInt64
}

public enum AutoDecision: Equatable, Sendable {
    case arrange(AutoIntent)
    case skipped(AutoKey, AutoSkipReason)
}

/// `.applied` means the valid plan was fully handled (including a valid no-move plan). Partial failures,
/// skipped application and cancelled application must use their respective outcomes and remain retryable.
public enum AutoCompletion: Sendable { case applied, skipped, failed, cancelled }

/// Pure S2 event coordination. Own one instance on the adapter's serial executor. No timers, observers,
/// window reads or movers live here. Supply monotonic seconds to receive/advance (a fake clock in checks).
/// Schedule the next wake at nextDeadline, and call advance with a fresh guarded snapshot. Each key has
/// a trailing 500 ms debounce bounded by 2 s from its first event; unrelated keys do not postpone it.
public struct AutoCoordinator: Sendable {
    private struct Burst: Sendable {
        let first: TimeInterval
        var deadline: TimeInterval
    }

    private var environment: AutoEnvironment?
    private var generation: UInt64 = 0
    private var sequence: UInt64 = 0
    private var pending: [AutoKey: Burst] = [:]
    private var inFlight: [AutoKey: AutoIntent] = [:]
    private var arranged = AutoState()

    public init() {}

    public var nextDeadline: TimeInterval? { pending.values.map(\.deadline).min() }

    /// Cancels pending and emitted work on any guard/context/preference transition, even if it later
    /// returns to its old value. Context changes retain successful per-place sets; layout/preference
    /// changes clear them so a changed arrangement or an Auto off/on cycle can run with unchanged IDs.
    public mutating func update(_ next: AutoEnvironment) {
        guard environment != next else { return }
        if let previous = environment,
           previous.layouts != next.layouts || previous.preferencesRevision != next.preferencesRevision {
            arranged = AutoState()
        }
        generation += 1
        pending.removeAll()
        // Emitted leases are invalidated by generation. Retain their identity until replaced/completed
        // so an old completion cannot accidentally remove newer work for the same key.
        environment = next
    }

    /// `key.screen` is the screen containing the new window's frame centre, as determined by the adapter.
    /// An open on an Auto screen always routes to Auto regardless of the normal place-new preference.
    @discardableResult
    public mutating func receive(_ event: AutoEvent, on key: AutoKey, at now: TimeInterval,
                                 environment next: AutoEnvironment) -> AutoRoute {
        update(next)
        if let reason = blocked(key, in: next) { return .ignored(reason) }
        guard next.layouts.arrangeSettings(desktop: key.desktop, screen: key.screen).arrangesAutomatically else {
            return event == .opened && next.placeNewWindows ? .placeNewWindow : .ignored(.disabled)
        }
        // A newer set event supersedes emitted work on this key only.
        inFlight[key] = nil
        let first = pending[key]?.first ?? now
        pending[key] = Burst(first: first, deadline: min(now + 0.5, first + 2.0))
        return .auto
    }

    /// A late/obsolete timer is harmless: only currently due bursts are drained. Window IDs come only
    /// from the requested screen. A tentative copy of S1's set guard avoids accepting a skipped plan.
    public mutating func advance(to now: TimeInterval, environment next: AutoEnvironment,
                                 windows: [WindowInfo]) -> [AutoDecision] {
        update(next)
        let due = pending.keys.filter { pending[$0]!.deadline <= now }.sorted {
            ($0.desktop, $0.screen) < ($1.desktop, $1.screen)
        }
        var decisions: [AutoDecision] = []
        for key in due {
            pending[key] = nil
            if let reason = blocked(key, in: next) { decisions.append(.skipped(key, reason)); continue }
            guard next.layouts.arrangeSettings(desktop: key.desktop, screen: key.screen).arrangesAutomatically else {
                decisions.append(.skipped(key, .disabled)); continue
            }
            let ids = Set(windows.filter { $0.screenUUID == key.screen }.map(\.windowID))
            var candidate = arranged
            guard candidate.shouldArrange(key: key.stateKey, ids: ids) else {
                decisions.append(.skipped(key, .unchanged)); continue
            }
            guard let plan = planAuto(next.layouts, windows: windows, screens: next.context.screens,
                                      desktops: next.context.desktops, screen: key.screen) else {
                decisions.append(.skipped(key, .noLayout)); continue
            }
            guard plan.moves.allSatisfy({ $0.to.isValid && ids.contains($0.windowID) }) else {
                decisions.append(.skipped(key, .invalidPlan)); continue
            }
            sequence += 1
            let work = AutoIntent(key: key, ids: ids, plan: plan, generation: generation, sequence: sequence)
            // Once an attempt can move windows, even a return to the previous ID set needs a retry
            // after partial/cancelled application. Only a successful completion records a set again.
            arranged.forget(key: key.stateKey)
            inFlight[key] = work
            decisions.append(.arrange(work))
        }
        return decisions
    }

    /// Pass this decision through the mover's stillValid closure. Updating the environment here also
    /// cancels work when the adapter discovers a change after planning but before/during application.
    public mutating func isCurrent(_ intent: AutoIntent, environment next: AutoEnvironment) -> Bool {
        update(next)
        return intent.generation == generation && inFlight[intent.key] == intent
            && blocked(intent.key, in: next) == nil
            && next.layouts.arrangeSettings(desktop: intent.key.desktop, screen: intent.key.screen).arrangesAutomatically
    }

    /// Returns true only when successful work was accepted into the set guard. Completion is one-shot;
    /// a stale or unsuccessful result never makes the same IDs look successfully handled.
    @discardableResult
    public mutating func complete(_ intent: AutoIntent, outcome: AutoCompletion,
                                  environment next: AutoEnvironment) -> Bool {
        let current = isCurrent(intent, environment: next)
        if inFlight[intent.key] == intent { inFlight[intent.key] = nil }
        guard current, outcome == .applied else { return false }
        return arranged.shouldArrange(key: intent.key.stateKey, ids: intent.ids)
    }

    private func blocked(_ key: AutoKey, in environment: AutoEnvironment) -> AutoSkipReason? {
        if environment.paused { return .paused }
        if environment.hasDraft { return .draft }
        if !environment.trusted { return .untrusted }
        guard environment.context.isIdentified, key.desktop > 0,
              environment.context.desktops[key.screen] == key.desktop,
              let screen = environment.context.screens.first(where: { $0.uuid == key.screen }),
              screen.visibleFrame.isValid else { return .contextChanged }
        return nil
    }
}
