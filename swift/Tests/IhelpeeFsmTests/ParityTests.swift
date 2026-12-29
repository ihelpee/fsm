import XCTest
@testable import IhelpeeFsm

/// Parity audit tests: behaviours of the TypeScript reference core (ts/src +
/// ts/test) that are NOT covered by ContractTests.swift / SuiteTests.swift.
///
/// Method: every behaviour was probed against the TS core with node
/// (`cd ts && node -e` against `dist/cjs`); the probe output is recorded in
/// the doc comment of each test as the "TS side" evidence, and the Swift
/// engine is asserted against it. The veredito (PARIDADE / DIVERGÊNCIA /
/// NÃO APLICÁVEL) of every item is tabulated in swift/PARITY.md.
///
/// Tests are split in two families:
/// - `testParity...`: behaviour PROVEN equal on both sides — a regression on
///   either side fails here;
/// - `testDivergence...`: a REAL divergence, documented with evidence from
///   both sides. These tests assert the CURRENT Swift behaviour and carry the
///   TS evidence in comments; per the audit rules the engine is NOT corrected,
///   so if the engine is ever fixed to match the TS core these tests must be
///   updated (that is their purpose: they fail loudly when parity changes).
final class ParityTests: XCTestCase {

    // MARK: - Harness

    private final class LogBox {
        var fired: [String] = []
    }

    private func logger(_ box: LogBox, _ id: String) -> (Lifecycle) -> Any? {
        return { _ in
            box.fired.append(id)
            return nil
        }
    }

    private func spec(
        init initialState: String? = nil,
        transitions: [[String: Any]]
    ) -> [String: Any] {
        var spec: [String: Any] = ["transitions": transitions]
        if let initialState {
            spec["init"] = initialState
        }
        return spec
    }

    private func tr(_ name: String, from: Any? = nil, to: Any) -> [String: Any] {
        var t: [String: Any] = ["name": name, "to": to]
        if let from { t["from"] = from }
        return t
    }

    private func machineWithHooks(
        _ spec: [String: Any],
        ids: [String],
        box: LogBox,
        veto: String? = nil
    ) throws -> Machine {
        var hooks: [String: [(Lifecycle) throws -> Any?]] = [:]
        for id in ids {
            let isVeto = (id == veto)
            hooks[id] = [{ _ in
                box.fired.append(id)
                return isVeto ? false : nil
            }]
        }
        return try Machine(spec: spec, hooks: hooks)
    }

    // MARK: - Resolution and fire (ts/src/jsm.ts transit/seek)

    /// TS side (node probe): with no init configured, a transition declared
    /// `from: 'none'` is available from the pseudo-state:
    ///   fsm = new StateMachine({transitions:[{name:'go',from:'none',to:'A'}]})
    ///   -> fsm.transitions() === ['go'], fsm.can('go') === true.
    /// Swift parity: same resolution — the pseudo-state 'none' is a real
    /// source state for declared transitions even when init is absent.
    func testParityTransitionFromPseudoStateWithoutInit() throws {
        let machine = try Machine(spec: spec(
            transitions: [tr("go", from: "none", to: "A")]
        ))
        XCTAssertEqual(machine.state, "none")
        XCTAssertEqual(machine.transitions(), ["go"])
        XCTAssertTrue(machine.can("go"))
        XCTAssertTrue(try machine.fire("go"))
        XCTAssertEqual(machine.state, "A")
    }

    /// TS side (node probe): `fire` of an unmapped event throws
    /// "transition is invalid in current state" and leaves the state
    /// unchanged (ts/test/errors.test.ts). Swift parity: fire throws
    /// InvalidTransition carrying the event name and the from-state.
    func testParityInvalidFireThrowsAndLeavesStateUnchanged() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("go", from: "A", to: "B")]
        ))
        XCTAssertThrowsError(try machine.fire("nope")) { error in
            guard let invalid = error as? InvalidTransition else {
                XCTFail("expected InvalidTransition, got \(error)")
                return
            }
            XCTAssertEqual(invalid.event, "nope")
            XCTAssertEqual(invalid.fromState, "A")
        }
        XCTAssertEqual(machine.state, "A")
    }

    /// TS side (node probe, issue #17 twin): when a lifecycle observer throws
    /// synchronously the pending flag is cleared before propagating
    /// (ts/src/jsm.ts observeEvents failTransit, #171 sync twin), so a later
    /// transition works:
    ///   methods.onBeforeStep throws -> fsm.step() throws, then fsm.other()
    ///   succeeds and moves to 'X'.
    /// Swift parity: a throwing hook propagates through fire and the machine
    /// stays usable (no pending latch exists in the synchronous engine, which
    /// is the Swift equivalent of "pending cleared").
    func testParityThrowingHookDoesNotPoisonTheMachine() throws {
        struct HookError: Error {}
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("step", from: "A", to: "B"),
                tr("other", from: "*", to: "X"),
            ]
        ))
        machine.observe(hookID: "onBeforeStep") { _ in throw HookError() }

        XCTAssertThrowsError(try machine.fire("step"))
        XCTAssertEqual(machine.state, "A", "state unchanged after the throw")

        // the machine still works: a second transition succeeds
        XCTAssertTrue(try machine.fire("other"))
        XCTAssertEqual(machine.state, "X")
    }

    // MARK: - Lifecycle halt semantics (ts/src/jsm.ts observeEvents)

    /// TS side (node probe): a synchronous observer returning false halts the
    /// transition (endTransit(false)); observers registered later still run
    /// in registration order per event. Evidence:
    ///   fsm.observe('onBeforeGo', 1st/2nd/3rd-veto) -> log ['first','second',
    ///   'third-veto'], fire returns false, state 'A'.
    /// Swift parity: hooks under one id run in registration order; the first
    /// `false` halts; hooks of later slots do not run.
    func testParityHookRegistrationOrderAndHalt() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("go", from: "A", to: "B")]
        ))
        let box = LogBox()
        machine.observe(hookID: "onBeforeGo", hook: logger(box, "first"))
        machine.observe(hookID: "onBeforeGo", hook: logger(box, "second"))
        machine.observe(hookID: "onBeforeGo") { _ in
            box.fired.append("third-veto")
            return false
        }
        machine.observe(hookID: "onTransition", hook: logger(box, "onTransition"))

        let result = try machine.fire("go")
        XCTAssertFalse(result)
        XCTAssertEqual(box.fired, ["first", "second", "third-veto"])
        XCTAssertEqual(machine.state, "A")
    }

    /// TS side (node probe): a halt at onEnterState (after the state-change
    /// step) keeps the new state:
    ///   methods.onEnterState returns false -> fsm.step() === false,
    ///   fsm.state === 'complete', onEnterComplete never ran.
    /// Swift parity: identical (SuiteTests.testHaltAfterStateChangeKeepsNewState
    /// covers the bare case; this test additionally proves the halt does not
    /// poison later transitions in Swift, mirroring TS endTransit(false) —
    /// the veto hook is event-scoped so the second transition is unaffected).
    func testParityHaltAfterStateChangeThenNextTransitionWorks() throws {
        let machine = try Machine(spec: spec(
            init: "none",
            transitions: [
                tr("step", from: "none", to: "complete"),
                tr("again", from: "complete", to: "done"),
            ]
        ))
        // event-scoped veto: only the 'step' transition halts
        machine.observe(hookID: "onEnterState") { ctx in ctx.event == "step" ? false : nil }

        XCTAssertFalse(try machine.fire("step"))
        XCTAssertEqual(machine.state, "complete")

        // the halt cleared the pending flag in TS (endTransit(false)); in
        // Swift the next transition simply runs: parity of outcome
        XCTAssertTrue(try machine.fire("again"))
        XCTAssertEqual(machine.state, "done")
    }

    /// TS side (node probe, contract v2 queue): a veto at onTransition (last
    /// "always" slot BEFORE the state change) leaves the state unchanged.
    ///   veto onTransition -> state 'none', fired = [onBeforeTransition,
    ///   onBeforeStep, onLeaveState, onLeaveNone, onTransition].
    /// Swift parity: same slot, same outcome (SuiteTests covers the family;
    /// this pins the exact boundary slot).
    func testParityVetoAtOnTransitionLeavesStateUnchanged() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(transitions: [tr("step", from: "none", to: "complete")]),
            ids: [
                "onBeforeTransition", "onBeforeStep",
                "onLeaveState", "onLeaveNone", "onTransition",
                "onEnterState", "onAfterTransition",
            ],
            box: box, veto: "onTransition"
        )
        box.fired = []
        XCTAssertFalse(try machine.fire("step"))
        XCTAssertEqual(machine.state, "none")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeStep",
            "onLeaveState", "onLeaveNone", "onTransition",
        ])
    }

    // MARK: - Introspection ordering

    /// TS side (node probe): transitions() lists state-specific mappings in
    /// declaration order, then wildcard mappings:
    ///   init 'stopped', transitions [prepare(stopped->ready), stop(*->stopped)]
    ///   -> fsm.transitions() === ['prepare','stop'].
    /// Swift parity: same CONTENT (state-specific plus wildcard); the Swift
    /// engine sorts (contract v2: "sorted"), so the order is deterministic.
    func testParityTransitionsContentMatchesTSSemantics() throws {
        let machine = try Machine(spec: spec(
            init: "stopped",
            transitions: [
                tr("prepare", from: "stopped", to: "ready"),
                tr("stop", from: "*", to: "stopped"),
            ]
        ))
        // TS: ['prepare','stop'] (declaration order); Swift sorts the same set
        XCTAssertEqual(machine.transitions(), ["prepare", "stop"])
        XCTAssertEqual(Set(machine.transitions()), Set(["prepare", "stop"]))
    }

    /// TS side (node probe against ts/dist/cjs): allStates() does NOT include
    /// the wildcard pseudo-state — probes:
    ///   P1 {init:'A', transitions:[{name:'noop',from:'A',to:'*'}]}
    ///      -> allStates ["none","A"] (no '*')
    ///   P2 {init:'A', transitions:[{name:'any',from:'*',to:'B'}]}
    ///      -> allStates ["none","A","B"] (no '*')
    /// and for this spec (init 'green' + 5 transitions) TS returns
    /// ['none','green','yellow','red','done'] in registration order.
    /// Swift parity: same CONTENT, no '*', sorted (contract v2: "sorted").
    /// This was previously a documented divergence (Swift wrongly included
    /// '*'); the engine was corrected and the test now proves parity.
    func testParityAllStatesExcludesWildcard() throws {
        let machine = try Machine(spec: spec(
            init: "green",
            transitions: [
                tr("warn", from: "green", to: "yellow"),
                tr("panic", from: "yellow", to: "red"),
                tr("calm", from: "red", to: "yellow"),
                tr("clear", from: "yellow", to: "green"),
                tr("finish", from: "green", to: "done"),
            ]
        ))
        // Swift: sorted, WITHOUT '*' — content parity with TS
        XCTAssertEqual(machine.allStates(), ["done", "green", "none", "red", "yellow"])
        // TS: ['none','green','yellow','red','done'] — same set, registration order
        let tsList: [String] = ["none", "green", "yellow", "red", "done"]
        XCTAssertEqual(Set(machine.allStates()), Set(tsList),
                       "content parity: Swift sorted states equal the TS list as a set")
    }

    /// TS side (node probe): allTransitions() lists in registration order and
    /// INCLUDES the implicit init transition:
    ///   init 'A' + [go] -> ['init','go'];
    ///   custom init {name:'boot',to:'A'} + [s1] -> ['boot','s1'].
    /// Swift parity decision (SuiteTests.testAllTransitions): the Swift engine
    /// lists only DECLARED events (no implicit 'init'). Content divergence on
    /// plain init; identical when init is declared as an explicit transition.
    func testDivergenceAllTransitionsOmitsImplicitInit() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("go", from: "A", to: "B")]
        ))
        XCTAssertEqual(machine.allTransitions(), ["go"])
        // TS: ['init','go']
        XCTAssertEqual(Set(machine.allTransitions()).union(["init"]),
                       Set(["init", "go"]),
                       "divergence is exactly the implicit init entry")
    }

    /// TS side (node probe): allTransitions() registration order with a
    /// wildcard and a custom init:
    ///   init {name:'boot',to:'A'} + [zeta, stop(*), alpha]
    ///   -> ['boot','zeta','stop','alpha'].
    /// Swift parity: same SET of declared events (boot is included because the
    /// custom init registers a real transition), sorted.
    func testParityCustomInitTransitionIsDeclared() throws {
        let machine = try Machine(spec: [
            "init": ["name": "boot", "to": "A"],
            "transitions": [
                tr("zeta", from: "A", to: "B"),
                tr("stop", from: "*", to: "stopped"),
                tr("alpha", from: "A", to: "C"),
            ],
        ])
        XCTAssertEqual(machine.state, "A")
        XCTAssertEqual(machine.allTransitions(), ["alpha", "boot", "stop", "zeta"])
        // TS set: {boot, zeta, stop, alpha}
    }

    // MARK: - Wildcards and no-ops (ts/src/config/config.ts configureTransitions)

    /// TS side (node probe): a transition WITHOUT `to` is a no-op —
    /// `to` defaults to the wildcard and resolves to the current state:
    ///   {name:'stay', from:'A'} -> can('stay') true, stay() === true,
    ///   state stays 'A', 'A' is a known state.
    /// Swift parity: missing "to" resolves to "*" at fire time (same no-op).
    func testParityMissingToIsNoop() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                ["name": "stay", "from": "A"],  // no "to": no-op
                tr("go", from: "A", to: "B"),
            ]
        ))
        XCTAssertTrue(machine.can("stay"))
        XCTAssertTrue(try machine.fire("stay"))
        XCTAssertEqual(machine.state, "A")
        XCTAssertTrue(machine.allStates().contains("A"))
    }

    /// TS side (node probe): a transition name declared from TWO states keeps
    /// one entry per state; allTransitions lists the name once:
    ///   [go: A->B, go: B->C] -> transitions() deduped, allTransitions
    ///   ['init','go'].
    /// Swift parity: same-name transitions across states work; the event is
    /// listed once in allTransitions (Set-based).
    func testParitySameNameDeclaredFromMultipleStates() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("go", from: "A", to: "B"),
                tr("go", from: "B", to: "C"),
            ]
        ))
        XCTAssertEqual(machine.allTransitions(), ["go"])
        XCTAssertEqual(machine.transitions(), ["go"])
        XCTAssertTrue(try machine.fire("go"))
        XCTAssertEqual(machine.state, "B")
        XCTAssertTrue(try machine.fire("go"))
        XCTAssertEqual(machine.state, "C")
    }

    /// TS side (node probe, issue #64): double wildcard does not change state:
    ///   {name:'step', from:'*'} (no to) -> state stays 'none' after fire.
    /// Swift parity: covered by SuiteTests.testIssue64DoubleWildcardDoesNotChangeState
    /// with the explicit to:"*" shape; this pins the missing-"to" shape too.
    func testParityDoubleWildcardWithMissingTo() throws {
        let machine = try Machine(spec: spec(
            transitions: [["name": "step", "from": "*"]]
        ))
        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(machine.can("step"))
        XCTAssertTrue(try machine.fire("step"))
        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(try machine.fire("step"))
        XCTAssertEqual(machine.state, "none")
    }

    // MARK: - Camelization (ts/src/util/camelize.ts)

    /// TS side (node probe): camelize splits on `_` and `-`, lowercases the
    /// first word and camel-joins the rest; edge cases:
    ///   'go-'  -> 'go'   (trailing empty word contributes nothing)
    ///   'a__b' -> 'aB'   (empty middle word skipped by charAt(0).toUpperCase())
    ///   'GO'   -> 'go'   (single word is lowercased)
    /// Swift parity: the engine's private camelize implements the same rules
    /// (observed through the generated hook ids below).
    func testParityCamelizeEdgeCases() throws {
        // 'go-' -> hook id onBeforeGo (TS: method 'go', hook onBeforeGo)
        let box1 = LogBox()
        let m1 = try machineWithHooks(
            spec(init: "A", transitions: [tr("go-", from: "A", to: "B")]),
            ids: ["onBeforeGo"], box: box1
        )
        box1.fired = []
        XCTAssertTrue(try m1.fire("go-"))
        XCTAssertEqual(m1.state, "B")
        XCTAssertEqual(box1.fired, ["onBeforeGo"])

        // 'a__b' -> hook id onBeforeAB (TS: method 'aB', hook onBeforeAB)
        let box2 = LogBox()
        let m2 = try machineWithHooks(
            spec(init: "A", transitions: [tr("a__b", from: "A", to: "B")]),
            ids: ["onBeforeAB"], box: box2
        )
        box2.fired = []
        XCTAssertTrue(try m2.fire("a__b"))
        XCTAssertEqual(m2.state, "B")
        XCTAssertEqual(box2.fired, ["onBeforeAB"])

        // 'GO' -> hook id onBeforeGo (TS: method 'go', hook onBeforeGo ran)
        let box3 = LogBox()
        let m3 = try machineWithHooks(
            spec(init: "A", transitions: [tr("GO", from: "A", to: "B")]),
            ids: ["onBeforeGo"], box: box3
        )
        box3.fired = []
        XCTAssertTrue(try m3.fire("GO"))
        XCTAssertEqual(m3.state, "B")
        XCTAssertEqual(box3.fired, ["onBeforeGo"])
    }

    /// TS side (node probe): state names camelize into hook ids with the
    /// first word lowercased: init 'FIRST', transition 'GO' to 'SECOND_STATE'
    /// -> hooks onLeaveFirst and onEnterSecondState fire, state ends verbatim
    /// at 'SECOND_STATE'.
    /// Swift parity: identical (SuiteTests.testCamelizedStateHookIds covers
    /// the firing; this pins the verbatim state name too).
    func testParityStateNameCamelizationKeepsVerbatimState() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(init: "FIRST", transitions: [tr("GO", from: "FIRST", to: "SECOND_STATE")]),
            ids: ["onBeforeGo", "onLeaveFirst", "onEnterSecondState"],
            box: box
        )
        box.fired = []
        XCTAssertTrue(try machine.fire("GO"))
        XCTAssertEqual(machine.state, "SECOND_STATE")
        XCTAssertEqual(box.fired, ["onBeforeGo", "onLeaveFirst", "onEnterSecondState"])
    }

    /// TS side (node probe): event names are kept VERBATIM in allTransitions
    /// (camelization only affects generated method/hook names):
    ///   ['do-with-dash','doAlreadyCamelized','do_with_underscore'] listed as-is.
    /// Swift parity: allTransitions returns the verbatim names.
    func testParityEventNamesVerbatimInIntrospection() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("do-with-dash", from: "A", to: "B"),
                tr("do_with_underscore", from: "B", to: "C"),
                tr("doAlreadyCamelized", from: "C", to: "D"),
            ]
        ))
        XCTAssertEqual(machine.allTransitions(),
                       ["do-with-dash", "doAlreadyCamelized", "do_with_underscore"])
    }

    // MARK: - Init forms (ts/src/config/config.ts configureInitTransition)

    /// TS side (node probe): init as an object with only `name` (no `to`)
    /// THROWS "transition is invalid in current state" at construction when
    /// no transition named `boot` exists:
    ///   new StateMachine({init:{name:'boot'},transitions:[]}) -> THREW.
    /// Swift divergence: the engine treats the missing `to` as SpecError
    /// (.missingInit) instead of letting an invalid transition throw at
    /// construction. Both reject the malformed init; the error surface and
    /// timing differ (documented in PARITY.md).
    func testDivergenceInitObjectWithoutToIsRejected() {
        // Swift side: construction throws SpecError.missingInit
        XCTAssertThrowsError(
            try Machine(spec: ["init": ["name": "boot"], "transitions": []])
        ) { error in
            guard let specError = error as? SpecError else {
                XCTFail("expected SpecError, got \(error)")
                return
            }
            // SpecError is enum with case missingInit; description check keeps
            // this robust against case renames
            XCTAssertTrue(
                specError.description.contains("init"),
                "expected an init-related SpecError, got \(specError)"
            )
        }
        // TS side (evidence): new StateMachine({init:{name:'boot'},transitions:[]})
        // throws Exception "transition is invalid in current state" — the
        // machine is never constructed. Same outcome (rejected), different
        // error type and message.
    }

    /// TS side (node probe): init object with only `name` but an EXPLICIT
    /// transition of the same name exists -> the init transition resolves
    /// through that mapping and the machine reaches its destination:
    ///   init {name:'boot'} + transitions [{name:'boot',from:'none',to:'A'}]
    ///   -> state 'A'.
    /// Swift divergence: the engine rejects the init object for missing `to`
    /// (SpecError.missingInit) and never consults an explicit transition of
    /// the same name. Documented in PARITY.md.
    func testDivergenceInitObjectWithoutToIgnoresExplicitTransition() {
        XCTAssertThrowsError(
            try Machine(spec: [
                "init": ["name": "boot"],
                "transitions": [tr("boot", from: "none", to: "A")],
            ])
        )
        // TS side (evidence): the same spec yields a machine in state 'A'
        // (the init transition 'boot' resolves none -> A through the declared
        // mapping). Swift cannot express this shape; see PARITY.md.
    }

    /// TS side (node probe): init object with only `from` (no `to`) THROWS at
    /// construction ("transition is invalid in current state"):
    ///   new StateMachine({init:{name:'boot',from:'booting'},transitions:[]}) -> THREW.
    /// Swift divergence: same rejection shape as testDivergenceInitObjectWithoutTo
    /// (SpecError.missingInit). Grouped here for completeness.
    func testDivergenceInitObjectWithFromOnlyIsRejected() {
        XCTAssertThrowsError(
            try Machine(spec: ["init": ["name": "boot", "from": "booting"], "transitions": []])
        )
    }

    /// TS side (node probe): init as an object with a FUNCTION `to` is
    /// evaluated at construction:
    ///   init {name:'boot', to: () => 'A'} -> state 'A';
    ///   to: () => undefined -> THREW at construction.
    /// Swift divergence: the spec language has no function destinations
    /// (contract v2 is spec-driven, strings only); a non-string `to` is
    /// rejected. NÃO APLICÁVEL for the contract, listed for completeness.
    func testDivergenceInitFunctionDestinationNotApplicable() {
        XCTAssertThrowsError(
            try Machine(spec: [
                "init": ["name": "boot", "to": 42],
                "transitions": [],
            ])
        )
        // TS side (evidence): function destinations work ('A') or throw
        // (undefined). The Swift spec language excludes them by design.
    }

    /// TS side (node probe): with no init configured the machine starts at
    /// the pseudo-state 'none' and NO lifecycle hook fires during
    /// construction (init is inactive):
    ///   methods onBeforeTransition/onInit never ran; state 'none'.
    /// Swift parity: the absent-init branch runs no lifecycle at all, so no
    /// hook fires during construction either.
    func testParityAbsentInitFiresNoLifecycle() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(transitions: []),
            ids: ["onBeforeTransition", "onInit", "onEnterState"],
            box: box
        )
        // TS: init inactive -> nothing fires. Swift: absent init -> the
        // engine runs no lifecycle during construction. Same outcome.
        XCTAssertTrue(box.fired.isEmpty)
        XCTAssertEqual(machine.state, "none")
    }

    /// TS side (node probe): with a plain init string, construction fires the
    /// implicit init transition and the on<Event>/on<State> shortcuts fire:
    ///   init 'solid' -> log ['onSolid','onInit'] (ts/test/lifecycle.test.ts).
    /// Swift parity: same (SuiteTests.testLifecycleEventsUsingShortcutNames);
    /// pinned here for the audit trail.
    func testParityPlainInitFiresImplicitInitLifecycle() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(init: "solid", transitions: [
                tr("melt", from: "solid", to: "liquid"),
            ]),
            ids: ["onSolid", "onInit", "onBeforeTransition"],
            box: box
        )
        // init 'none' -> 'solid': onEnterSolid/onSolid fire; the engine's
        // implicit init also runs onBeforeTransition (always-slot)
        XCTAssertEqual(box.fired, ["onBeforeTransition", "onSolid", "onInit"])
        XCTAssertEqual(machine.state, "solid")
    }

    // MARK: - Data (ts/src/config/config.ts configureData)

    /// TS side (node probe): data is mixed into the machine instance and is
    /// MUTABLE (fsm.v = 99 changes the machine); data may be an object or a
    /// function (called with the constructor args).
    /// Swift divergence: `data` is a `let [String: Any]` snapshot — readable
    /// but immutable, and function-shaped data is not supported (the spec
    /// language carries plain dictionaries only). Read access parity holds;
    /// mutability and function data do not. Documented in PARITY.md.
    func testDivergenceDataIsImmutableSnapshotInSwift() throws {
        var specDict: [String: Any] = ["init": "A", "transitions": []]
        // Swift spec language: plain dictionary only (no function data)
        specDict["data"] = ["v": 1]
        let machine = try Machine(spec: specDict)
        XCTAssertEqual(machine.data["v"] as? Int, 1)
        // TS side (evidence): fsm.v = 99 mutates the machine; Swift's data
        // is a let-bound dictionary — no mutation surface exists. Parity of
        // READ access only; the divergence is the missing write surface.
    }

    // MARK: - Errors and custom handlers (ts/src/jsm.ts onInvalidTransition)

    /// TS side (node probe): the invalid-transition handler is user
    /// customizable — methods.onInvalidTransition can RETURN a value instead
    /// of throwing:
    ///   fsm.step2() === 'custom error', state unchanged.
    /// Swift divergence: InvalidTransition is a fixed engine error; there is
    /// no user-overridable handler (no plugin/method surface). fire always
    /// throws. Documented in PARITY.md (NÃO APLICÁVEL ao contrato v2, que
    /// exige "raises an error").
    func testDivergenceNoCustomInvalidTransitionHandler() throws {
        let machine = try Machine(spec: spec(
            transitions: [
                tr("step1", from: "none", to: "A"),
                tr("step2", from: "A", to: "B"),
            ]
        ))
        // Swift: always throws, no customization point
        XCTAssertThrowsError(try machine.fire("step2"))
        XCTAssertEqual(machine.state, "none")
        // TS side (evidence): with methods.onInvalidTransition defined,
        // fsm.step2() returns 'custom error' instead of throwing.
    }

    /// TS side (node probe): the state setter throws
    /// "use transitions to change state". Swift parity: `state` is
    /// `private(set)` — the compiler enforces the same rule at build time.
    func testParityStateIsWriteProtected() throws {
        let machine = try Machine(spec: spec(init: "A", transitions: []))
        XCTAssertEqual(machine.state, "A")
        // TS: assignment throws at runtime; Swift: not assignable at all
        // (compile-time). Same guarantee, stronger mechanism.
        XCTAssertTrue(machine.is("A"))
    }

    // MARK: - Reserved names (ts/src/config/config.ts RESERVED_NAMES)

    /// TS side (node probe): a transition named after a reserved member is
    /// rejected at construction:
    ///   {name:'state'} -> THREW 'transition name "state" is reserved'.
    /// Swift divergence: the engine has no dynamic method dispatch, so
    /// transition names cannot shadow members; reserved names are accepted.
    /// The spec schema (spec/machine.schema.json) constrains names to
    /// ^[A-Za-z][A-Za-z0-9_]*$ but does not list reserved names. Documented
    /// in PARITY.md (security tier: "where the language has the concept").
    func testDivergenceReservedTransitionNamesAccepted() throws {
        // Swift: 'state' as an event name is accepted (no method is generated)
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("state", from: "A", to: "B")]
        ))
        XCTAssertTrue(machine.can("state"))
        XCTAssertTrue(try machine.fire("state"))
        XCTAssertEqual(machine.state, "B")
        // TS side (evidence): the same spec throws
        // 'transition name "state" is reserved' at construction.
    }

    // MARK: - observeUnchangedState (ts/src/jsm.ts transit)

    /// TS side (node probe): with observeUnchangedState: true, a from == to
    /// transition fires the enter/leave families too:
    ///   log ['onLeaveState','onEnterState','onLeaveState','onEnterState']
    ///   (the init transition none->A also fires them because from != to...
    ///   actually init 'A' means init fires none->A: leave/enter fire there).
    /// Swift divergence: the engine has no observeUnchangedState option; the
    /// contract v2 queue is fixed (enter/leave only when from != to). The
    /// option is TS-API-only (contracts/SUITE.md tier 3). NÃO APLICÁVEL.
    func testDivergenceNoObserveUnchangedStateOption() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(init: "A", transitions: [tr("noop", from: "A", to: "A")]),
            ids: ["onLeaveState", "onEnterState", "onLeaveA", "onEnterA"],
            box: box
        )
        box.fired = []
        XCTAssertTrue(try machine.fire("noop"))
        // contract v2: from == to skips enter/leave families
        XCTAssertTrue(box.fired.isEmpty)
        // TS side (evidence): with observeUnchangedState the same spec fires
        // onLeaveState/onEnterState (and onLeaveA/onEnterA).
    }

    // MARK: - Pending transitions (async lifecycle, TS-only)

    /// TS side (node probe): during an async transition the pending flag is
    /// set; can() returns false and fire throws "transition is invalid while
    /// previous transition is still in progress":
    ///   onBeforeA returns a Promise -> isPending() true, can('a') false,
    ///   fsm.a() throws the pending message.
    /// Swift divergence: the synchronous engine has no pending concept —
    /// there is no async lifecycle (contract v2 is synchronous-only;
    /// contracts/SUITE.md tier 3). NÃO APLICÁVEL; pinned here so the absence
    /// is deliberate, not accidental.
    func testDivergenceNoPendingConceptInSynchronousEngine() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("a", from: "A", to: "B")]
        ))
        // Swift: no isPending()/pending surface exists at all; fire is
        // synchronous and cannot overlap. The API absence IS the parity
        // decision (documented in PARITY.md).
        XCTAssertTrue(machine.can("a"))
        XCTAssertTrue(try machine.fire("a"))
        XCTAssertEqual(machine.state, "B")
        // TS side (evidence): during an async hook isPending() === true,
        // can() === false, and a nested fire throws the pending exception.
    }

    // MARK: - Lifecycle context (ts/src/jsm.ts transit LifecycleContext)

    /// TS side (ts/test/lifecycle.test.ts): every lifecycle observer receives
    /// the context { event, transition, from, to } plus the CURRENT state
    /// (the logger helper records `current`): before the state change
    /// current === from, after it current === to.
    /// Swift parity: the Lifecycle context carries event/transition/from/to;
    /// the "current state" is observable through the machine itself
    /// (machine.state) at hook time — pinned here for both halves.
    func testParityLifecycleContextFieldsAndCurrentState() throws {
        // The observer runs synchronously inside fire(), so a plain captured
        // box is safe (no escaping across concurrency domains).
        final class Seen {
            var from: [String] = []
            var to: [String] = []
            var event: [String] = []
            var current: [String] = []
        }
        let seen = Seen()

        let machine = try Machine(spec: spec(
            init: "none",
            transitions: [tr("step", from: "none", to: "complete")]
        ))
        // hooks attached after construction: init already happened
        machine.observe(hookID: "onBeforeStep") { ctx in
            seen.from.append(ctx.from)
            seen.to.append(ctx.to)
            seen.event.append(ctx.event)
            seen.current.append(machine.state)
            return nil
        }
        machine.observe(hookID: "onEnterComplete") { ctx in
            seen.from.append(ctx.from)
            seen.to.append(ctx.to)
            seen.event.append(ctx.event)
            seen.current.append(machine.state)
            return nil
        }

        XCTAssertTrue(try machine.fire("step"))
        XCTAssertEqual(seen.event, ["step", "step"])
        XCTAssertEqual(seen.from, ["none", "none"])
        XCTAssertEqual(seen.to, ["complete", "complete"])
        // TS logger semantics: current === from before the change,
        // current === to after it
        XCTAssertEqual(seen.current, ["none", "complete"])
    }

    // MARK: - Custom init transition lifecycle (ts parity deep-dive)

    /// TS side (ts/test + node probe): a custom init transition
    /// {name:'boot', from:'booting', to:'complete'} runs its FULL lifecycle
    /// during construction (onBeforeTransition, onBeforeBoot, onLeaveState,
    /// onLeaveBooting, onTransition, onEnterState, onEnterComplete,
    /// onAfterTransition, onAfterBoot) and is listed in allTransitions.
    /// Swift parity: SuiteTests.testCustomInitTransition covers the order;
    /// this pins the allTransitions listing together with the state.
    func testParityCustomInitTransitionFullLifecycleAndListing() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            [
                "init": ["name": "boot", "from": "booting", "to": "complete"],
                "transitions": [tr("step1", from: "A", to: "B")],
            ],
            ids: [
                "onBeforeTransition", "onBeforeBoot",
                "onLeaveState", "onLeaveBooting",
                "onTransition",
                "onEnterState", "onEnterComplete",
                "onAfterTransition", "onAfterBoot",
            ],
            box: box
        )
        XCTAssertEqual(machine.state, "complete")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeBoot",
            "onLeaveState", "onLeaveBooting",
            "onTransition",
            "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterBoot",
        ])
        XCTAssertEqual(machine.allTransitions(), ["boot", "step1"])
        // TS: allTransitions ['boot','step1'] as well (registration order)
    }

    /// TS side (node probe): a custom init transition whose `from` is the
    /// wildcard '*' is registered under the wildcard map:
    ///   init {name:'boot', from:'*', to:'A'} -> state 'A',
    ///   allTransitions ['boot'].
    /// Swift parity: the engine registers wildcard `from` init transitions
    /// under the wildcard map; same observable outcome.
    func testParityCustomInitFromWildcard() throws {
        let machine = try Machine(spec: [
            "init": ["name": "boot", "from": "*", "to": "A"],
            "transitions": [],
        ])
        XCTAssertEqual(machine.state, "A")
        XCTAssertEqual(machine.allTransitions(), ["boot"])
    }

    // MARK: - Contract v2 callbacks filtering (spec-driven hooks)

    /// TS side (ts/test/contract.test.ts runner): hooks whose target event
    /// list does not include the fired event never run; '*' matches any.
    /// Evidence (contract fixture lifecycle.json): onBefore targets
    /// {open, close} only — firing an unlisted event skips them.
    /// Swift parity: the engine's callbackFilter implements the same rule
    /// (fires(hookID:event:)); pinned with a spec-driven machine.
    func testParityCallbacksEventFiltering() throws {
        let box = LogBox()
        let machine = try Machine(spec: [
            "init": "closed",
            "transitions": [
                tr("open", from: "closed", to: "opened"),
                tr("close", from: "opened", to: "closed"),
                tr("explode", from: "*", to: "boom"),
            ],
            "callbacks": [
                "onBefore": ["open": ["open", "close"]],
                "onState": ["opened": ["open"], "closed": ["close"]],
            ],
        ])
        // attach a logging hook under the spec-generated ids: the filter
        // still applies (the id is in callbackFilter), so 'explode' skips
        machine.observe(hookID: "onBeforeOpen") { _ in
            box.fired.append("onBeforeOpen")
            return nil
        }
        machine.observe(hookID: "onOpened") { _ in
            box.fired.append("onOpened")
            return nil
        }
        box.fired = []

        XCTAssertTrue(try machine.fire("open"))
        XCTAssertEqual(box.fired, ["onBeforeOpen", "onOpened"])

        box.fired = []
        XCTAssertTrue(try machine.fire("explode"))
        // 'explode' is not in the onBefore target list nor the onState list
        XCTAssertTrue(box.fired.isEmpty, "hooks filtered out for unlisted event")
    }

    func testParityIsAcceptsArrayMembership() throws {
        // TS core (jsm.ts:48-52): is() accepts a string OR an array
        // (membership). Probes (node, ts/dist/cjs, init 'A', step A→B):
        //   is(['A','B']) === true; is(['Z']) === false; is('A') === true.
        // Swift adapts with an overload (contracts/SUITE.md tier 1: `is` is
        // portable; the membership behaviour is what must match, not the
        // surface syntax).
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [tr("step", from: "A", to: "B")]
        ))
        XCTAssertTrue(machine.is(["A", "B"]))
        XCTAssertFalse(machine.is(["Z"]))
        XCTAssertTrue(machine.is("A"))
        XCTAssertTrue(try machine.fire("step"))
        XCTAssertTrue(machine.is(["B", "C"]))
        XCTAssertFalse(machine.is([]))
    }
}