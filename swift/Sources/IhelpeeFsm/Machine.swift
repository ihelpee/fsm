import Foundation

/// Raised when firing an event unavailable in the current state.
public struct InvalidTransition: Error, CustomStringConvertible {
    public let event: String
    public let fromState: String

    public init(event: String, fromState: String) {
        self.event = event
        self.fromState = fromState
    }

    public var description: String {
        "transition is invalid in current state: \(event) from \(fromState)"
    }
}

/// Errors thrown while building a Machine from a specification.
public enum SpecError: Error, CustomStringConvertible {
    case missingInit
    case missingTo(String)
    case emptyFromList(String)

    public var description: String {
        switch self {
        case .missingInit: return "fsm: init state is required"
        case .missingTo(let name): return "fsm: transition \(name): to state is required"
        case .emptyFromList(let name): return "fsm: transition \(name): from list is empty"
        }
    }
}

/// The context handed to every lifecycle hook, mirroring the TypeScript
/// core's LifecycleContext: `event` and `transition` are the event being
/// fired; `from` and `to` are the transition endpoints.
public struct Lifecycle {
    public let event: String
    public let from: String
    public let to: String
    public let transition: String

    public init(event: String, from: String, to: String) {
        self.event = event
        self.from = from
        self.to = to
        self.transition = event
    }
}

/// A finite state machine built from a specification dictionary.
///
/// Reads the language-neutral specification (spec/) and passes contract v2
/// (contracts/README.md): the full lifecycle queue, halt semantics, data
/// and `is()`. Semantics mirror the TypeScript reference core:
///
/// - `fire` throws `InvalidTransition` when the event has no mapping,
///   leaving the state unchanged;
/// - `fire` returns `false` when a hook halts the transition by returning
///   the boolean `false`;
/// - a halt before the state-change step leaves the state unchanged; after
///   it, the state has already changed (parity with the TS core);
/// - construction fires an implicit `init` transition (hooks only run when
///   they list `init`, and no observer can be attached before construction).
public final class Machine {
    public private(set) var state: String

    /// The key/value pairs of `spec.data`, readable from the machine.
    public let data: [String: Any]

    private var states: Set<String>
    private var map: [String: [String: String]] = [:]
    private var wildcard: [String: String] = [:]

    /// Observers registered via observe(hookID:hook:), keyed by hook id.
    private var observers: [String: [(Lifecycle) throws -> Any?]] = [:]

    /// Hook id -> event list it fires for, derived from `spec.callbacks`.
    private var callbackFilter: [String: Set<String>] = [:]

    private static let wildcardKey = "*"

    /// The pseudo-state the implicit init transition leaves from.
    private static let pseudoInitState = "none"

    public init(spec: [String: Any], preRegisteredHooks: [String: [(Lifecycle) throws -> Any?]] = [:]) throws {
        // init is either a plain state name (the common case) or an object
        // with the custom init transition form (TS parity: a real transition
        // runs during construction); missing init leaves the machine at the
        // "none" pseudo-state, as the TS core does.
        // init is either a plain state name (the common case), an object with
        // the custom init transition form (TS parity: a real transition runs
        // during construction), or absent — in which case the TS core
        // defaults to { name: 'init', from: 'none' } and the machine starts
        // at the pseudo-state.
        enum InitForm {
            case plain(String)
            case custom(name: String, from: String, to: String)
            case absent
        }
        let initForm: InitForm
        switch spec["init"] {
        case let name as String where !name.isEmpty:
            initForm = .plain(name)
        case is [String: Any]:
            let initDict = spec["init"] as! [String: Any]
            let initName = (initDict["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "init"
            guard let initState = (initDict["to"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) else {
                throw SpecError.missingInit
            }
            let initFrom = (initDict["from"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? Machine.pseudoInitState
            initForm = .custom(name: initName, from: initFrom, to: initState)
        case nil:
            initForm = .absent
        default:
            throw SpecError.missingInit
        }

        data = (spec["data"] as? [String: Any]) ?? [:]
        state = Machine.pseudoInitState
        // the pseudo init state is a known state, as in the TS core
        var knownStates: Set<String> = [Machine.pseudoInitState]
        if case .plain(let initialState) = initForm {
            knownStates.insert(initialState)
        }

        let transitions = spec["transitions"] as? [[String: Any]] ?? []
        for transition in transitions {
            let name = (transition["name"] as? String) ?? ""
            // TS parity: a missing "to" is a no-op transition; the contract
            // runner keeps the explicit `to: "*"` form for no-ops, but both
            // shapes resolve to the current state at fire time.
            let to = (transition["to"] as? String) ?? Machine.wildcardKey
            guard !to.isEmpty else {
                throw SpecError.missingTo(name)
            }

            let fromSpec = transition["from"] ?? Machine.wildcardKey
            let froms: [String]
            if let one = fromSpec as? String {
                froms = [one]
            } else if let many = fromSpec as? [String] {
                froms = many
            } else {
                froms = []
            }
            guard !froms.isEmpty else {
                throw SpecError.emptyFromList(name)
            }

            // every state named in the spec is known, as in the TS core's
            // addState/mapTransition: every :from state and every concrete
            // :to state. The wildcard "*" itself is NEVER a known state
            // (TS parity, node probes against ts/dist/cjs):
            //   P1 {init:'A', transitions:[{name:'noop',from:'A',to:'*'}]}
            //      -> TS allStates ["none","A"] (no '*');
            //   P2 {init:'A', transitions:[{name:'any',from:'*',to:'B'}]}
            //      -> TS allStates ["none","A","B"] (no '*').
            // "*" remains a key of the transition map (from:'*' resolution
            // keeps working) — it is only excluded from allStates().
            if to != Machine.wildcardKey {
                knownStates.insert(to)
            }
            for from in froms {
                if from == Machine.wildcardKey {
                    wildcard[name] = to
                } else {
                    knownStates.insert(from)
                    map[from, default: [:]][name] = to
                }
            }
        }
        states = knownStates

        callbackFilter = Machine.parseCallbacks(spec["callbacks"])
        observers = Machine.parseHooks(spec["callbacks"])
        // hooks attached before construction observe the init transition too
        for (id, list) in preRegisteredHooks {
            observers[id, default: []].append(contentsOf: list)
        }

        switch initForm {
        case .custom(let name, let from, let to):
            // The custom init transition: a real transition registered from
            // `init.from` (the pseudo-state when omitted) to `init.to`, run
            // during construction so its full lifecycle fires (TS parity).
            states.insert(to)
            if from == Machine.wildcardKey {
                wildcard[name] = to
            } else {
                states.insert(from)
                map[from, default: [:]][name] = to
            }
            _ = try runLifecycle(event: name, from: from, to: to)
        case .plain(let initialState):
            // The implicit init transition: from the pseudo-state to spec.init.
            // With no observers attached yet (and callbacks that do not list
            // 'init'), nothing observable happens; the state ends at spec.init.
            _ = try runLifecycle(event: "init", from: Machine.pseudoInitState, to: initialState)
        case .absent:
            // no init configured: the machine starts and stays at the
            // pseudo-state, as the TS core does (init is inactive).
            break
        }
    }

    /// Builds a machine with lifecycle hooks attached BEFORE construction, so
    /// the implicit (or custom) init transition is observable during it —
    /// parity with the TS suite attaching logger methods via `methods`, which
    /// the core runs the init transition against.
    public convenience init(spec: [String: Any], hooks: [String: [(Lifecycle) throws -> Any?]]) throws {
        try self.init(spec: spec, preRegisteredHooks: hooks)
    }

    /// True when the current state equals `target`.
    public func `is`(_ target: String) -> Bool {
        state == target
    }

    /// True when the current state is a member of `targets` (parity with
    /// the TypeScript core's `is([...])` array membership; see
    /// contracts/SUITE.md tier 1 — `is` is portable). Probe TS:
    /// `is(['A','B'])` with state 'A' → true; `is(['Z'])` → false.
    public func `is`(_ targets: [String]) -> Bool {
        targets.contains(state)
    }

    public func can(_ event: String) -> Bool {
        map[state]?[event] != nil || wildcard[event] != nil
    }

    public func cannot(_ event: String) -> Bool {
        !can(event)
    }

    /// Runs the event through the full lifecycle queue.
    ///
    /// Throws `InvalidTransition` when the event is unavailable from the
    /// current state, leaving the state unchanged. Returns `true` when the
    /// transition completed, or `false` when a hook halted it by returning
    /// the boolean `false` (subsequent hooks do not run; when the halt
    /// happens after the state-change step, the state has already changed).
    /// Errors thrown by a lifecycle hook propagate through `fire` (issue
    /// #17: hook exceptions are NOT swallowed).
    @discardableResult
    public func fire(_ event: String) throws -> Bool {
        guard let declared = map[state]?[event] ?? wildcard[event] else {
            throw InvalidTransition(event: event, fromState: state)
        }
        // TS parity: to "*" resolves to the current state at fire time,
        // making the transition a no-op.
        let to = declared == Machine.wildcardKey ? state : declared
        return try runLifecycle(event: event, from: state, to: to)
    }

    /// Attaches a lifecycle hook under the given hook id (e.g. `onBeforeOpen`,
    /// `onLeaveClosed`, `onOpen`). The hook receives the lifecycle context and
    /// may return the boolean `false` to halt the transition; anything else
    /// (including `nil` and `true`) lets it continue. A hook may throw; the
    /// error propagates through `fire` (issue #17: exceptions in lifecycle
    /// events are NOT swallowed).
    public func observe(hookID: String, hook: @escaping (Lifecycle) throws -> Any?) {
        observers[hookID, default: []].append(hook)
    }

    /// Events available from the current state (state-specific plus
    /// wildcard), sorted.
    public func transitions() -> [String] {
        let names = Set(map[state]?.keys ?? [:].keys).union(wildcard.keys)
        return names.sorted()
    }

    /// Every state known to the machine, sorted.
    public func allStates() -> [String] {
        states.sorted()
    }

    /// Every event declared, sorted.
    public func allTransitions() -> [String] {
        let names = Set(map.values.flatMap { $0.keys }).union(wildcard.keys)
        return names.sorted()
    }

    private func addState(_ name: String) {
        states.insert(name)
    }

    // MARK: - Lifecycle

    /// Runs the fixed lifecycle queue (contract v2, contracts/README.md) and
    /// reports whether it completed. The queue:
    ///
    /// 1. onBeforeTransition   (always)
    /// 2. onBefore<Event>      (always)
    /// 3. onLeaveState         (from != to)
    /// 4. onLeave<From>        (from != to)
    /// 5. onTransition         (always)
    /// 6. -- state change --   (from != to)
    /// 7. onEnterState         (from != to)
    /// 8. onEnter<To>          (from != to)
    /// 9. on<To>               (from != to)
    /// 10. onAfterTransition   (always)
    /// 11. onAfter<Event>      (always)
    /// 12. on<Event>           (always)
    private func runLifecycle(event: String, from: String, to: String) throws -> Bool {
        let context = Lifecycle(event: event, from: from, to: to)
        let changed = from != to

        let before: [[String]] = [
            ["onBeforeTransition"],
            [Machine.camelizePrepended("onBefore", event)],
        ] + (changed
            ? [["onLeaveState"], [Machine.camelizePrepended("onLeave", from)]]
            : [])
            + [["onTransition"]]

        for slot in before {
            if try !runSlot(slot, context, event: event) {
                return false
            }
        }

        // Step 6: the state change. A halt after this point leaves the
        // state already changed (parity with the TypeScript core).
        if changed {
            addState(to)
            state = to
        }

        let after: [[String]] = (changed
            ? [["onEnterState"],
               [Machine.camelizePrepended("onEnter", to)],
               [Machine.camelizePrepended("on", to)]]
            : [])
            + [
                ["onAfterTransition"],
                [Machine.camelizePrepended("onAfter", event)],
                [Machine.camelizePrepended("on", event)],
            ]

        for slot in after {
            if try !runSlot(slot, context, event: event) {
                return false
            }
        }
        return true
    }

    /// Runs every observer of every hook id in the slot, in registration
    /// order. Returns false as soon as a hook halts with `false`. Errors
    /// thrown by a hook propagate (issue #17: hook exceptions are NOT
    /// swallowed).
    private func runSlot(_ hookIDs: [String], _ context: Lifecycle, event: String) throws -> Bool {
        for id in hookIDs {
            guard fires(id, event: event) else { continue }
            for observer in observers[id] ?? [] {
                if let result = try observer(context) as? Bool, result == false {
                    return false
                }
            }
        }
        return true
    }

    /// Whether the hook id fires for the given event. Hook ids registered by
    /// the spec's `callbacks` carry the event list of their target (the `"*"`
    /// target matches any event); hooks attached dynamically via
    /// observe(hookID:hook:) are not in the filter and fire unconditionally.
    private func fires(_ hookID: String, event: String) -> Bool {
        guard let events = callbackFilter[hookID] else { return true }
        return events.contains(event) || events.contains(Machine.wildcardKey)
    }

    /// Builds the default no-op observers implied by a `callbacks` section,
    /// mirroring how the TypeScript runner translates the callbacks JSON into
    /// no-op instance methods: every hook id the fixture registers gets a
    /// hook attached, so its position in the lifecycle queue is observable
    /// even before user hooks are attached via observe(hookID:hook:).
    private static func parseHooks(_ raw: Any?) -> [String: [(Lifecycle) -> Any?]] {
        var hooks: [String: [(Lifecycle) -> Any?]] = [:]
        guard let callbacks = raw as? [String: Any] else { return hooks }
        let noop: (Lifecycle) -> Any? = { _ in nil }
        func add(_ hookID: String) {
            hooks[hookID, default: []].append(noop)
        }
        for (family, targetsAny) in callbacks {
            let targets = (targetsAny as? [String: Any]) ?? [:]
            let events = eventsOf(targets)
            switch family {
            case "onBeforeTransition":
                add("onBeforeTransition")
            case "onBefore":
                for event in events { add("onBefore" + cap(event)) }
            case "onLeaveState":
                add("onLeaveState")
            case "onLeave":
                for state in targets.keys where state != wildcardKey {
                    add("onLeave" + cap(state))
                }
            case "onTransition":
                add("onTransition")
            case "onEnterState":
                add("onEnterState")
            case "onEnter":
                for state in targets.keys where state != wildcardKey {
                    add("onEnter" + cap(state))
                }
            case "onState":
                for state in targets.keys where state != wildcardKey {
                    add("on" + cap(state))
                }
            case "onAfterTransition":
                add("onAfterTransition")
            case "onAfter":
                for event in events { add("onAfter" + cap(event)) }
            case "on":
                for event in events { add("on" + cap(event)) }
            default:
                break
            }
        }
        return hooks
    }

    // MARK: - Callbacks

    /// Parses `spec.callbacks` (family -> target -> event or [events]) into
    /// the per-hook-id event filter. Each hook id inherits the event list of
    /// the target that generated it (the `"*"` target matches any event);
    /// families whose hook id does not encode the target (onTransition,
    /// onLeaveState, onEnterState, onBeforeTransition, onAfterTransition)
    /// inherit the union of their targets' lists.
    private static func parseCallbacks(_ raw: Any?) -> [String: Set<String>] {
        var filter: [String: Set<String>] = [:]
        guard let callbacks = raw as? [String: Any] else { return filter }
        func add(_ hookID: String, _ events: Set<String>) {
            filter[hookID, default: []].formUnion(events)
        }
        for (family, targetsAny) in callbacks {
            let targets = (targetsAny as? [String: Any]) ?? [:]
            let events = eventsOf(targets)
            switch family {
            case "onBeforeTransition":
                add("onBeforeTransition", events)
            case "onBefore":
                for (target, list) in targets {
                    add("onBefore" + cap(target), eventsOf([target: list]))
                }
            case "onLeaveState":
                add("onLeaveState", events)
            case "onLeave":
                for (target, list) in targets where target != wildcardKey {
                    add("onLeave" + cap(target), eventsOf([target: list]))
                }
            case "onTransition":
                add("onTransition", events)
            case "onEnterState":
                add("onEnterState", events)
            case "onEnter":
                for (target, list) in targets where target != wildcardKey {
                    add("onEnter" + cap(target), eventsOf([target: list]))
                }
            case "onState":
                for (target, list) in targets where target != wildcardKey {
                    add("on" + cap(target), eventsOf([target: list]))
                }
            case "onAfterTransition":
                add("onAfterTransition", events)
            case "onAfter":
                for (target, list) in targets {
                    add("onAfter" + cap(target), eventsOf([target: list]))
                }
            case "on":
                for (target, list) in targets {
                    add("on" + cap(target), eventsOf([target: list]))
                }
            default:
                break
            }
        }
        return filter
    }

    /// Union of the event lists across all targets of one family.
    private static func eventsOf(_ targets: [String: Any]) -> Set<String> {
        var events = Set<String>()
        for value in targets.values {
            if let one = value as? String {
                events.insert(one)
            } else if let many = value as? [String] {
                many.forEach { events.insert($0) }
            }
        }
        return events
    }

    /// Camelizes a label the way the TS core does: words split on `_` and `-`
    /// are joined camelCase with the first word lowercased (SECOND_STATE ->
    /// secondState, GO -> go, DO_IT -> doIt); single lowercase words pass
    /// through untouched.
    private static func camelize(_ label: String) -> String {
        guard !label.isEmpty else { return label }
        let words = label.split(separator: "-", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: "_", omittingEmptySubsequences: false) }
            .map(String.init)
        if words.count == 1, let first = words[0].first, first.isLowercase {
            return label
        }
        var result = (words.first ?? "").lowercased()
        for word in words.dropFirst() {
            guard let head = word.first else { continue }
            result += String(head).uppercased() + word.dropFirst().lowercased()
        }
        return result
    }

    /// Prepends a prefix to a camelized label: event `open` -> `onBeforeOpen`,
    /// state `open-door` -> `onLeaveOpenDoor`.
    private static func camelizePrepended(_ prepend: String, _ label: String) -> String {
        let camelized = camelize(label)
        guard let first = camelized.first else { return prepend }
        return prepend + String(first).uppercased() + camelized.dropFirst()
    }

    /// Camelizes a target so it can be suffixed to a hook prefix:
    /// event `open` -> `Open`, state `closed` -> `Closed`.
    private static func cap(_ target: String) -> String {
        camelizePrepended("", target)
    }
}
