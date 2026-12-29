import XCTest
@testable import IhelpeeFsm

/// Canonical suite tier 1 (contracts/SUITE.md): the portable behaviour tests
/// of the TypeScript origin suite (ts/test/), written idiomatically against
/// the Swift engine API. Mirrors go/suite_test.go and rust/tests/suite.rs in
/// the parity decisions each language documents inline.
///
/// TypeScript-only mechanisms (factory/apply, dynamic method dispatch,
/// async/promise lifecycle, observe() attachment, plugins) are skipped per
/// SUITE.md tier 3 — each skip is documented where the origin test lives.
final class SuiteTests: XCTestCase {

    // MARK: - Harness

    /// A shared log box: every logging hook pushes its hook id into it.
    private final class LogBox {
        var fired: [String] = []
    }

    /// Logging hook factory: appends `id` to the box when the hook fires.
    private func logger(_ box: LogBox, _ id: String) -> (Lifecycle) -> Any? {
        return { _ in
            box.fired.append(id)
            return nil
        }
    }

    /// Shorthand spec builder: optional init + transition tuples.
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

    /// Fires an event that must complete (never halted, never invalid).
    private func fire(_ machine: Machine, _ event: String,
                      file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(try machine.fire(event), "fire(\(event)) was halted",
                      file: file, line: line)
    }

    /// Builds a machine with logging hooks attached BEFORE construction, so
    /// the implicit (or custom) init transition is observable during it —
    /// parity with the TS suite's logger methods. The caller resets the log
    /// after construction when it only cares about later events.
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

    // MARK: - Wildcards (ts/test/wildcards.test.ts)

    func testWildcardFromAllowsTransitionFromAnyState() throws {
        let machine = try Machine(spec: spec(
            init: "stopped",
            transitions: [
                tr("prepare", from: "stopped", to: "ready"),
                tr("start", from: "ready", to: "running"),
                tr("resume", from: "paused", to: "running"),
                tr("pause", from: "running", to: "paused"),
                tr("stop", from: "*", to: "stopped"),
            ]
        ))

        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        XCTAssertEqual(machine.state, "ready")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        try fire(machine, "start")
        XCTAssertEqual(machine.state, "running")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        try fire(machine, "start")
        try fire(machine, "pause")
        XCTAssertEqual(machine.state, "paused")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        // the wildcard transition (stop) is included in available transitions
        XCTAssertEqual(machine.transitions(), ["prepare", "stop"])
        try fire(machine, "prepare")
        XCTAssertEqual(machine.transitions(), ["start", "stop"])
        try fire(machine, "start")
        XCTAssertEqual(machine.transitions(), ["pause", "stop"])
        try fire(machine, "stop")
        XCTAssertEqual(machine.transitions(), ["prepare", "stop"])
    }

    func testMissingFromAllowsTransitionFromAnyState() throws {
        // a transition without `from` applies from every state (TS parity:
        // Config.configureTransitions defaults a missing from to the wildcard)
        let machine = try Machine(spec: [
            "init": "stopped",
            "transitions": [
                ["name": "prepare", "from": "stopped", "to": "ready"],
                ["name": "start", "from": "ready", "to": "running"],
                ["name": "resume", "from": "paused", "to": "running"],
                ["name": "pause", "from": "running", "to": "paused"],
                ["name": "stop", "to": "stopped"], // no from: wildcard
            ],
        ])

        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        XCTAssertEqual(machine.state, "ready")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        try fire(machine, "start")
        XCTAssertEqual(machine.state, "running")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        try fire(machine, "prepare")
        try fire(machine, "start")
        try fire(machine, "pause")
        XCTAssertEqual(machine.state, "paused")
        try fire(machine, "stop")
        XCTAssertEqual(machine.state, "stopped")

        XCTAssertEqual(machine.transitions(), ["prepare", "stop"])
        try fire(machine, "prepare")
        XCTAssertEqual(machine.transitions(), ["start", "stop"])
        try fire(machine, "start")
        XCTAssertEqual(machine.transitions(), ["pause", "stop"])
        try fire(machine, "stop")
        XCTAssertEqual(machine.transitions(), ["prepare", "stop"])
    }

    func testWildcardFromAllowsTransitionToStateNeverDeclaredAsFrom() throws {
        // 'mystery' is only ever declared in :to, never in :from — it still
        // becomes a known state (every :to state is registered at construction)
        let machine = try Machine(spec: spec(
            transitions: [
                tr("step", from: "none", to: "mystery"),
                tr("other", from: "*", to: "complete"),
            ]
        ))

        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(machine.can("step"))
        XCTAssertTrue(machine.can("other"))

        try fire(machine, "step")

        XCTAssertEqual(machine.state, "mystery")
        XCTAssertFalse(machine.can("step"))
        XCTAssertTrue(machine.can("other"))
    }

    func testWildcardToAllowsNoopTransitions() throws {
        // Parity decision: the TS core also accepts a missing :to as a no-op;
        // both shapes resolve to the current state at fire time. The suite
        // uses the explicit `to: "*"` form (the spec schema requires :to).
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("stayA", from: "A", to: "*"),
                tr("stayB", from: "B", to: "*"),
                tr("noop", from: "*", to: "*"),
                tr("step", from: "A", to: "B"),
            ]
        ))

        XCTAssertEqual(machine.state, "A")
        XCTAssertTrue(machine.can("noop"))
        XCTAssertTrue(machine.can("step"))
        XCTAssertTrue(machine.can("stayA"))
        XCTAssertFalse(machine.can("stayB"))

        try fire(machine, "stayA")
        XCTAssertEqual(machine.state, "A")
        try fire(machine, "noop")
        XCTAssertEqual(machine.state, "A")

        try fire(machine, "step")
        XCTAssertEqual(machine.state, "B")
        XCTAssertTrue(machine.can("noop"))
        XCTAssertFalse(machine.can("step"))
        XCTAssertFalse(machine.can("stayA"))
        XCTAssertTrue(machine.can("stayB"))

        try fire(machine, "stayB")
        XCTAssertEqual(machine.state, "B")
        try fire(machine, "noop")
        XCTAssertEqual(machine.state, "B")
    }

    func testNoopTransitionsWithMultipleFromStates() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("step", from: "A", to: "B"),
                tr("noop1", from: ["A", "B"], to: "*"),
                tr("noop2", from: "*", to: "*"),
                tr("noop3", from: ["A", "B"], to: "*"),
                tr("noop4", from: "*", to: "*"),
            ]
        ))

        XCTAssertEqual(machine.state, "A")
        XCTAssertTrue(machine.can("step"))
        for event in ["noop1", "noop2", "noop3", "noop4"] {
            XCTAssertTrue(machine.can(event), "can(\(event))")
        }

        for event in ["noop1", "noop2", "noop3", "noop4"] {
            try fire(machine, event)
            XCTAssertEqual(machine.state, "A")
        }

        try fire(machine, "step")
        XCTAssertEqual(machine.state, "B")
        XCTAssertFalse(machine.can("step"))
        for event in ["noop1", "noop2", "noop3", "noop4"] {
            XCTAssertTrue(machine.can(event), "can(\(event)) at B")
            try fire(machine, event)
            XCTAssertEqual(machine.state, "B")
        }
    }

    // MARK: - Transitions (ts/test/transitions.test.ts, synchronous part)

    func testBasicTransitionFromStateToState() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("step1", from: "A", to: "B"),
                tr("step2", from: "B", to: "C"),
                tr("step3", from: "C", to: "D"),
            ]
        ))

        XCTAssertEqual(machine.state, "A")
        try fire(machine, "step1")
        XCTAssertEqual(machine.state, "B")
        try fire(machine, "step2")
        XCTAssertEqual(machine.state, "C")
        try fire(machine, "step3")
        XCTAssertEqual(machine.state, "D")
    }

    func testMultipleTransitionsWithSameName() throws {
        let machine = try Machine(spec: spec(
            init: "hungry",
            transitions: [
                tr("eat", from: "hungry", to: "satisfied"),
                tr("eat", from: "satisfied", to: "full"),
                tr("eat", from: "full", to: "sick"),
                tr("rest", from: "*", to: "hungry"),
            ]
        ))

        XCTAssertEqual(machine.state, "hungry")
        XCTAssertTrue(machine.can("eat"))
        XCTAssertTrue(machine.can("rest"))

        try fire(machine, "eat")
        XCTAssertEqual(machine.state, "satisfied")
        XCTAssertTrue(machine.can("eat"))
        XCTAssertTrue(machine.can("rest"))

        try fire(machine, "eat")
        XCTAssertEqual(machine.state, "full")
        XCTAssertTrue(machine.can("eat"))
        XCTAssertTrue(machine.can("rest"))

        try fire(machine, "eat")
        XCTAssertEqual(machine.state, "sick")
        XCTAssertFalse(machine.can("eat"))
        XCTAssertTrue(machine.can("rest"))

        try fire(machine, "rest")
        XCTAssertEqual(machine.state, "hungry")
        XCTAssertTrue(machine.can("eat"))
        XCTAssertTrue(machine.can("rest"))
    }

    func testTransitionsWithMultipleFromStates() throws {
        let machine = try Machine(spec: spec(
            transitions: [
                tr("start", from: "none", to: "green"),
                tr("warn", from: ["green", "red"], to: "yellow"),
                tr("panic", from: ["green", "yellow"], to: "red"),
                tr("clear", from: ["red", "yellow"], to: "green"),
            ]
        ))

        XCTAssertEqual(machine.allStates(), ["green", "none", "red", "yellow"])
        XCTAssertEqual(machine.allTransitions(), ["clear", "panic", "start", "warn"])

        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(machine.can("start"))
        XCTAssertFalse(machine.can("warn"))
        XCTAssertFalse(machine.can("panic"))
        XCTAssertFalse(machine.can("clear"))
        XCTAssertEqual(machine.transitions(), ["start"])

        try fire(machine, "start")
        XCTAssertEqual(machine.state, "green")
        XCTAssertFalse(machine.can("start"))
        XCTAssertTrue(machine.can("warn"))
        XCTAssertTrue(machine.can("panic"))
        XCTAssertFalse(machine.can("clear"))
        XCTAssertEqual(machine.transitions(), ["panic", "warn"])

        try fire(machine, "warn")
        XCTAssertEqual(machine.state, "yellow")
        XCTAssertFalse(machine.can("start"))
        XCTAssertFalse(machine.can("warn"))
        XCTAssertTrue(machine.can("panic"))
        XCTAssertTrue(machine.can("clear"))
        XCTAssertEqual(machine.transitions(), ["clear", "panic"])

        try fire(machine, "panic")
        XCTAssertEqual(machine.state, "red")
        XCTAssertTrue(machine.can("warn"))
        XCTAssertFalse(machine.can("panic"))
        XCTAssertTrue(machine.can("clear"))
        XCTAssertEqual(machine.transitions(), ["clear", "warn"])

        try fire(machine, "clear")
        XCTAssertEqual(machine.state, "green")
        XCTAssertFalse(machine.can("start"))
        XCTAssertTrue(machine.can("warn"))
        XCTAssertTrue(machine.can("panic"))
        XCTAssertFalse(machine.can("clear"))
        XCTAssertEqual(machine.transitions(), ["panic", "warn"])
    }

    func testNoopTransitionDoesNotTriggerEnterLeaveLifecycle() throws {
        // from == to: the enter/leave families never fire, only the
        // transition-event families do (contract v2 queue).
        let box = LogBox()
        let ids = [
            "onBeforeTransition", "onBeforeNoop",
            "onLeaveState", "onLeaveNone",
            "onTransition",
            "onEnterState", "onEnterNone", "onNone",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ]
        let machine = try machineWithHooks(
            spec(init: "none", transitions: [tr("noop", from: "none", to: "none")]),
            ids: ids, box: box
        )
        box.fired = [] // reset after construction (init does not fire noop hooks)

        XCTAssertEqual(machine.state, "none")
        try fire(machine, "noop")
        XCTAssertEqual(machine.state, "none")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeNoop", "onTransition",
            "onAfterTransition", "onAfterNoop", "onNoop",
        ])
    }

    func testDashedAndUnderscoreEventNamesCamelizeHookIds() throws {
        // Parity decision: the TypeScript core camelizes generated method and
        // hook names (do-with-dash -> doWithDash method; onBeforeDoWithDash
        // hook id). Swift has no dynamic method dispatch, so events fire by
        // their exact name; the engine camelizes hook ids the same way the
        // TS core does (contract v2: "Hook ids camelize the target").
        let box = LogBox()
        let ids = [
            "onBeforeDoWithDash", "onBeforeDoWithUnderscore",
            "onBeforeDoAlreadyCamelized",
        ]
        let machine = try machineWithHooks(
            spec(
                init: "A",
                transitions: [
                    tr("do-with-dash", from: "A", to: "B"),
                    tr("do_with_underscore", from: "B", to: "C"),
                    tr("doAlreadyCamelized", from: "C", to: "D"),
                ]
            ),
            ids: ids, box: box
        )
        box.fired = []

        // event names are kept verbatim
        XCTAssertEqual(machine.allTransitions(),
                       ["do-with-dash", "doAlreadyCamelized", "do_with_underscore"])

        XCTAssertEqual(machine.state, "A")
        try fire(machine, "do-with-dash")
        XCTAssertEqual(machine.state, "B")
        try fire(machine, "do_with_underscore")
        XCTAssertEqual(machine.state, "C")
        try fire(machine, "doAlreadyCamelized")
        XCTAssertEqual(machine.state, "D")

        XCTAssertEqual(box.fired, ids)
    }

    func testCamelizedStateHookIds() throws {
        // State names with dashes/underscores camelize into hook ids too,
        // matching the TS core's camelize.prepended. Note the TS rule also
        // lowercases the first word: SECOND_STATE -> secondState (hook
        // onEnterSecondState), FIRST -> first (onLeaveFirst), GO -> go
        // (onBeforeGo), DO_IT -> doIt (onBeforeDoIt).
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(
                init: "FIRST",
                transitions: [tr("GO", from: "FIRST", to: "SECOND_STATE")]
            ),
            ids: ["onBeforeGo", "onLeaveFirst", "onEnterSecondState"],
            box: box
        )
        box.fired = []

        XCTAssertEqual(machine.state, "FIRST")
        try fire(machine, "GO")
        XCTAssertEqual(machine.state, "SECOND_STATE")
        XCTAssertEqual(box.fired, ["onBeforeGo", "onLeaveFirst", "onEnterSecondState"])
    }

    // MARK: - Lifecycle (ts/test/lifecycle.test.ts, synchronous part)

    func testLifecycleEventsOccurInCorrectOrder() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(transitions: [tr("step", from: "none", to: "complete")]),
            ids: [
                "onBeforeTransition", "onBeforeStep",
                "onLeaveState", "onLeaveNone", "onLeaveComplete",
                "onTransition",
                "onEnterState", "onEnterNone", "onEnterComplete",
                "onAfterTransition", "onAfterStep",
            ],
            box: box
        )
        // no init is configured in this spec: like the TS core (init
        // inactive), construction fires no lifecycle hooks — the log is
        // empty and the machine starts at the pseudo-state "none"
        XCTAssertTrue(box.fired.isEmpty)

        XCTAssertEqual(machine.state, "none")
        try fire(machine, "step")
        XCTAssertEqual(machine.state, "complete")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeStep",
            "onLeaveState", "onLeaveNone",
            "onTransition",
            "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        ])
    }

    func testLifecycleEventsUsingShortcutNames() throws {
        // the on<Event> / on<State> shortcut families fire for their event
        // or destination state
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(
                init: "solid",
                transitions: [
                    tr("melt", from: "solid", to: "liquid"),
                    tr("freeze", from: "liquid", to: "solid"),
                    tr("vaporize", from: "liquid", to: "gas"),
                    tr("condense", from: "gas", to: "liquid"),
                ]
            ),
            ids: ["onNone", "onSolid", "onLiquid", "onGas", "onInit",
                  "onMelt", "onFreeze", "onVaporize", "onCondense"],
            box: box
        )

        XCTAssertEqual(machine.state, "solid")
        // construction fired the init transition: onSolid (state = to) and
        // onInit (event = init)
        XCTAssertEqual(box.fired, ["onSolid", "onInit"])
        box.fired = []

        try fire(machine, "melt")
        XCTAssertEqual(machine.state, "liquid")
        XCTAssertEqual(box.fired, ["onLiquid", "onMelt"])
    }

    func testLifecycleEventsAreCancelable() throws {
        // halt semantics (contract v2): when a hook returns false, the
        // transition stops — subsequent hooks and queue steps do not run and
        // fire returns false. A halt before the state-change step leaves the
        // state unchanged; after it, the state has already changed.
        struct CancelCase {
            let veto: String
            let stateAfter: String
            let fired: [String]
        }
        let cases: [CancelCase] = [
            CancelCase(
                veto: "onBeforeTransition", stateAfter: "none",
                fired: ["onBeforeTransition"]),
            CancelCase(
                veto: "onBeforeStep", stateAfter: "none",
                fired: ["onBeforeTransition", "onBeforeStep"]),
            CancelCase(
                veto: "onLeaveState", stateAfter: "none",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState"]),
            CancelCase(
                veto: "onLeaveNone", stateAfter: "none",
                fired: ["onBeforeTransition", "onBeforeStep",
                        "onLeaveState", "onLeaveNone"]),
            CancelCase(
                veto: "onTransition", stateAfter: "none",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState",
                        "onLeaveNone", "onTransition"]),
            CancelCase(
                veto: "onEnterState", stateAfter: "complete",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState",
                        "onLeaveNone", "onTransition", "onEnterState"]),
            CancelCase(
                veto: "onEnterComplete", stateAfter: "complete",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState",
                        "onLeaveNone", "onTransition", "onEnterState",
                        "onEnterComplete"]),
            CancelCase(
                veto: "onAfterTransition", stateAfter: "complete",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState",
                        "onLeaveNone", "onTransition", "onEnterState",
                        "onEnterComplete", "onAfterTransition"]),
            CancelCase(
                veto: "onAfterStep", stateAfter: "complete",
                fired: ["onBeforeTransition", "onBeforeStep", "onLeaveState",
                        "onLeaveNone", "onTransition", "onEnterState",
                        "onEnterComplete", "onAfterTransition", "onAfterStep"]),
        ]

        let ids = [
            "onBeforeTransition", "onBeforeStep",
            "onLeaveState", "onLeaveNone",
            "onTransition",
            "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        ]
        for (i, testCase) in cases.enumerated() {
            let box = LogBox()
            let machine = try machineWithHooks(
                spec(transitions: [tr("step", from: "none", to: "complete")]),
                ids: ids, box: box, veto: testCase.veto
            )
            box.fired = []

            let result = try machine.fire("step")
            XCTAssertFalse(result, "case \(i): fire was halted at \(testCase.veto)")
            XCTAssertEqual(machine.state, testCase.stateAfter, "case \(i): state")
            XCTAssertEqual(box.fired, testCase.fired, "case \(i): fired sequence")
        }
    }

    func testHaltWithMultipleHooksOnSameId() throws {
        // two hooks share one id; the first returning false halts the
        // transition, so the second hook and every later queue step are skipped
        let machine = try Machine(spec: spec(
            init: "none",
            transitions: [tr("step", from: "none", to: "complete")]
        ))

        let box = LogBox()
        machine.observe(hookID: "onBeforeTransition", hook: logger(box, "onBeforeTransition"))
        machine.observe(hookID: "onBeforeStep") { _ in box.fired.append("veto-a"); return false }
        machine.observe(hookID: "onBeforeStep") { _ in box.fired.append("veto-b"); return nil }
        machine.observe(hookID: "onTransition", hook: logger(box, "onTransition"))

        let result = try machine.fire("step")
        XCTAssertFalse(result)
        XCTAssertEqual(box.fired, ["onBeforeTransition", "veto-a"])
        XCTAssertEqual(machine.state, "none")
    }

    func testHaltAfterStateChangeKeepsNewState() throws {
        // parity with the TypeScript core: a veto at onEnterState happens
        // after the state-change step, so fire returns false but the state
        // has already changed.
        let machine = try Machine(spec: spec(
            init: "none",
            transitions: [tr("step", from: "none", to: "complete")]
        ))

        let box = LogBox()
        machine.observe(hookID: "onEnterState") { _ in return false }
        machine.observe(hookID: "onEnterComplete", hook: logger(box, "onEnterComplete"))

        let result = try machine.fire("step")
        XCTAssertFalse(result)
        XCTAssertEqual(machine.state, "complete")
        XCTAssertTrue(box.fired.isEmpty, "onEnterComplete must not run after the veto")
    }

    func testLifecycleEventsForTransitionsWithMultipleFromOrToStates() throws {
        let box = LogBox()
        let machine = try machineWithHooks(
            spec(
                init: "hungry",
                transitions: [
                    tr("eat", from: "hungry", to: "satisfied"),
                    tr("eat", from: "satisfied", to: "full"),
                    tr("rest", from: ["satisfied", "full"], to: "hungry"),
                ]
            ),
            ids: [
                "onBeforeTransition", "onBeforeEat", "onBeforeRest",
                "onLeaveState", "onLeaveHungry", "onLeaveSatisfied", "onLeaveFull",
                "onTransition",
                "onEnterState", "onEnterHungry", "onEnterSatisfied", "onEnterFull",
                "onAfterTransition", "onAfterEat", "onAfterRest",
            ],
            box: box
        )
        XCTAssertEqual(machine.state, "hungry")
        box.fired = []

        try fire(machine, "eat")
        XCTAssertEqual(machine.state, "satisfied")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeEat",
            "onLeaveState", "onLeaveHungry",
            "onTransition",
            "onEnterState", "onEnterSatisfied",
            "onAfterTransition", "onAfterEat",
        ])
        box.fired = []

        try fire(machine, "eat")
        XCTAssertEqual(machine.state, "full")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeEat",
            "onLeaveState", "onLeaveSatisfied",
            "onTransition",
            "onEnterState", "onEnterFull",
            "onAfterTransition", "onAfterEat",
        ])
        box.fired = []

        try fire(machine, "rest")
        XCTAssertEqual(machine.state, "hungry")
        XCTAssertEqual(box.fired, [
            "onBeforeTransition", "onBeforeRest",
            "onLeaveState", "onLeaveFull",
            "onTransition",
            "onEnterState", "onEnterHungry",
            "onAfterTransition", "onAfterRest",
        ])
    }

    func testCustomInitTransition() throws {
        // init as an object: a real transition runs during construction, so
        // the enter/leave lifecycle hooks of that transition fire. Parity:
        // allTransitions lists the custom init transition like any declared
        // one; the machine rests in the init destination.
        let box = LogBox()
        let machine = try machineWithHooks(
            [
                "init": ["name": "boot", "from": "booting", "to": "complete"],
                "transitions": [
                    tr("step1", from: "A", to: "B"),
                    tr("step2", from: "B", to: "C"),
                ],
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
        XCTAssertEqual(machine.allTransitions(), ["boot", "step1", "step2"])
        // the machine rests in "complete", which declares no transitions
        XCTAssertEqual(machine.transitions(), [])
    }

    func testCustomInitTransitionWithDefaultFrom() throws {
        // init object without `from`: the pseudo-state "none" is the source
        // (TS parity: Config.configureInitTransition merges the default
        // { name: 'init', from: 'none' }).
        let machine = try Machine(spec: [
            "init": ["name": "boot", "to": "A"],
            "transitions": [
                tr("step1", from: "A", to: "B"),
                tr("step2", from: "B", to: "C"),
            ],
        ])

        XCTAssertEqual(machine.state, "A")
        XCTAssertEqual(machine.allStates(), ["A", "B", "C", "none"])
        XCTAssertEqual(machine.allTransitions(), ["boot", "step1", "step2"])
        XCTAssertEqual(machine.transitions(), ["step1"])
    }

    // MARK: - Introspection (ts/test/introspection.test.ts)

    func testIs() throws {
        let machine = try Machine(spec: spec(
            init: "green",
            transitions: [
                tr("warn", from: "green", to: "yellow"),
                tr("panic", from: "yellow", to: "red"),
                tr("calm", from: "red", to: "yellow"),
                tr("clear", from: "yellow", to: "green"),
            ]
        ))

        XCTAssertEqual(machine.state, "green")
        XCTAssertTrue(machine.is("green"))
        XCTAssertFalse(machine.is("yellow"))

        try fire(machine, "warn")
        XCTAssertEqual(machine.state, "yellow")
        XCTAssertFalse(machine.is("green"))
        XCTAssertTrue(machine.is("yellow"))
        // Parity decision: the TS core's is() also accepts a list of states;
        // the Swift API takes a single target string (contract v2: is(target)).
    }

    func testCanAndCannot() throws {
        let machine = try Machine(spec: spec(
            init: "green",
            transitions: [
                tr("warn", from: "green", to: "yellow"),
                tr("panic", from: "yellow", to: "red"),
                tr("calm", from: "red", to: "yellow"),
            ]
        ))

        XCTAssertEqual(machine.state, "green")
        XCTAssertTrue(machine.can("warn"))
        XCTAssertFalse(machine.can("panic"))
        XCTAssertFalse(machine.can("calm"))
        XCTAssertFalse(machine.cannot("warn"))
        XCTAssertTrue(machine.cannot("panic"))
        XCTAssertTrue(machine.cannot("calm"))

        try fire(machine, "warn")
        XCTAssertEqual(machine.state, "yellow")
        XCTAssertFalse(machine.can("warn"))
        XCTAssertTrue(machine.can("panic"))
        XCTAssertFalse(machine.can("calm"))
        XCTAssertTrue(machine.cannot("warn"))
        XCTAssertFalse(machine.cannot("panic"))
        XCTAssertTrue(machine.cannot("calm"))

        try fire(machine, "panic")
        XCTAssertEqual(machine.state, "red")
        XCTAssertFalse(machine.can("warn"))
        XCTAssertFalse(machine.can("panic"))
        XCTAssertTrue(machine.can("calm"))
        XCTAssertTrue(machine.cannot("warn"))
        XCTAssertTrue(machine.cannot("panic"))
        XCTAssertFalse(machine.cannot("calm"))

        // unknown events never crash the query
        XCTAssertFalse(machine.can("jibber"))
        XCTAssertTrue(machine.cannot("jabber"))
    }

    func testAllStates() throws {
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

        // the Swift engine sorts (contract: "every state ... sorted"); the
        // TS core lists in registration order. Both sides exclude the
        // wildcard pseudo-state "*" (node probe P1/P2: allStates never
        // contains '*') and include the init pseudo-state "none".
        XCTAssertEqual(machine.allStates(), ["done", "green", "none", "red", "yellow"])
    }

    func testAllTransitions() throws {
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

        // Parity decision: the Swift engine reports only the events declared
        // in the spec (the implicit init transition is not a declared
        // transition); the TS core also lists "init".
        XCTAssertEqual(machine.allTransitions(), ["calm", "clear", "finish", "panic", "warn"])
    }

    func testValidTransitions() throws {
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

        XCTAssertEqual(machine.state, "green")
        XCTAssertEqual(machine.transitions(), ["finish", "warn"])

        try fire(machine, "warn")
        XCTAssertEqual(machine.state, "yellow")
        XCTAssertEqual(machine.transitions(), ["clear", "panic"])

        try fire(machine, "panic")
        XCTAssertEqual(machine.state, "red")
        XCTAssertEqual(machine.transitions(), ["calm"])

        try fire(machine, "calm")
        XCTAssertEqual(machine.state, "yellow")
        XCTAssertEqual(machine.transitions(), ["clear", "panic"])

        try fire(machine, "clear")
        XCTAssertEqual(machine.state, "green")
        XCTAssertEqual(machine.transitions(), ["finish", "warn"])

        try fire(machine, "finish")
        XCTAssertEqual(machine.state, "done")
        XCTAssertEqual(machine.transitions(), [])
    }

    // MARK: - Errors (ts/test/errors.test.ts, portable part)

    func testInvalidTransitionRaisesAndLeavesStateUnchanged() throws {
        let machine = try Machine(spec: spec(
            transitions: [
                tr("step1", from: "none", to: "A"),
                tr("step2", from: "A", to: "B"),
            ]
        ))

        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(machine.can("step1"))
        XCTAssertFalse(machine.can("step2"))

        XCTAssertThrowsError(try machine.fire("step2")) { error in
            guard let invalid = error as? InvalidTransition else {
                XCTFail("expected InvalidTransition, got \(error)")
                return
            }
            XCTAssertEqual(invalid.event, "step2")
            XCTAssertEqual(invalid.fromState, "none")
        }
        XCTAssertEqual(machine.state, "none")
    }

    func testHookErrorPropagates() throws {
        // issue #17: exceptions in lifecycle events are NOT swallowed. In
        // Swift a hook throws; fire must propagate the error instead of
        // eating it (the TS core lets the exception bubble up through fire).
        struct HookError: Error {}
        let machine = try Machine(spec: spec(
            transitions: [tr("step", from: "none", to: "complete")]
        ))
        machine.observe(hookID: "onTransition") { _ in throw HookError() }

        XCTAssertEqual(machine.state, "none")
        XCTAssertThrowsError(try machine.fire("step")) { error in
            XCTAssertTrue(error is HookError, "expected the hook error, got \(error)")
        }
    }

    // MARK: - Data (ts/test/construction.test.ts data part, contract v2)

    func testDataIsReadable() throws {
        // data is merged into the machine and readable through the accessor
        let machine = try Machine(spec: [
            "init": "A",
            "transitions": [
                tr("step1", from: "A", to: "B"),
                tr("step2", from: "B", to: "C"),
            ],
            "data": ["value": 42, "author": "fsm"],
        ])

        XCTAssertEqual(machine.state, "A")
        XCTAssertEqual(machine.data["value"] as? Int, 42)
        XCTAssertEqual(machine.data["author"] as? String, "fsm")

        try fire(machine, "step1")
        XCTAssertEqual(machine.state, "B")
        // data survives transitions
        XCTAssertEqual(machine.data["value"] as? Int, 42)
        XCTAssertEqual(machine.data["author"] as? String, "fsm")
    }

    // MARK: - Issues (ts/test/issues.test.ts)

    func testIssue12FireReturnValues() throws {
        // fire returns true on success and false when a hook halts the
        // transition. (The TS suite also asserts a Promise for async hooks;
        // the async lifecycle is TypeScript-only per contracts/SUITE.md
        // tier 3.)
        let machine = try Machine(spec: spec(
            init: "none",
            transitions: [
                tr("go", from: "none", to: "A"),
                tr("cancelled", from: "A", to: "X"),
            ]
        ))

        XCTAssertTrue(try machine.fire("go"), "successful transition returns true")
        XCTAssertEqual(machine.state, "A")

        machine.observe(hookID: "onBeforeCancelled") { _ in false }
        XCTAssertFalse(try machine.fire("cancelled"), "halted transition returns false")
        XCTAssertEqual(machine.state, "A")
    }

    func testIssue64DoubleWildcardDoesNotChangeState() throws {
        // from '*' and to '*': the destination resolves to the current state,
        // so firing never changes the state.
        let machine = try Machine(spec: spec(
            transitions: [tr("step", from: "*", to: "*")]
        ))

        XCTAssertEqual(machine.state, "none")
        XCTAssertTrue(machine.can("step"))

        try fire(machine, "step")
        XCTAssertEqual(machine.state, "none")
        try fire(machine, "step")
        XCTAssertEqual(machine.state, "none")
    }

    // MARK: - Construction (ts/test/construction.test.ts, non-factory part)

    func testConstructionWithInitState() throws {
        let machine = try Machine(spec: spec(
            init: "A",
            transitions: [
                tr("step1", from: "A", to: "B"),
                tr("step2", from: "B", to: "C"),
            ]
        ))

        XCTAssertEqual(machine.state, "A")
        XCTAssertEqual(machine.allStates(), ["A", "B", "C", "none"])
        XCTAssertEqual(machine.allTransitions(), ["step1", "step2"])
        XCTAssertEqual(machine.transitions(), ["step1"])
    }

    func testConstructionWithoutInitStartsAtNone() throws {
        // The TS core defaults init to { name: 'init', from: 'none' }; the
        // Swift engine mirrors that with the "none" pseudo-state.
        let machine = try Machine(spec: spec(
            transitions: [
                tr("init", from: "none", to: "A"),
                tr("step1", from: "A", to: "B"),
                tr("step2", from: "B", to: "C"),
            ]
        ))

        XCTAssertEqual(machine.state, "none")
        XCTAssertEqual(machine.allStates(), ["A", "B", "C", "none"])
        XCTAssertEqual(machine.allTransitions(), ["init", "step1", "step2"])
        XCTAssertEqual(machine.transitions(), ["init"])
    }
}