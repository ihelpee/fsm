package io.github.ihelpee.fsm

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Parity audit proof tests (kotlin/PARITY.md).
 *
 * Method: every behaviour below was first observed on the TypeScript reference
 * core (`ts/src/`) by probing its built CJS bundle with node
 * (`cd ts && node -e "...require('./dist/cjs/index')..."`), then asserted
 * against the Kotlin engine. Each test names the TS probe that produced the
 * expectation, so the reader can re-run either side.
 *
 * The file has two sections:
 *
 *  - PARITY: behaviour the two engines agree on. These must pass.
 *  - DIVERGENCE: behaviour where the engines genuinely differ. These tests
 *    pin the Kotlin engine's ACTUAL behaviour and carry the TS evidence in a
 *    comment. They are documentation, not corrections. Each divergence id
 *    (D01..D18) is cross-referenced in PARITY.md. The audit's follow-up
 *    CORRECTED two schema-valid-input bugs (D13 camelize tail, D18 is([...])):
 *    those tests now assert parity with the TS core instead of pinning the
 *    divergence.
 *
 * Re-running the TS side of a probe:
 *   cd ts && node -e "const SM=require('./dist/cjs/index').default; ..."
 */
class ParityTest {

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------

    private fun spec(
        init: Any? = null,
        transitions: List<Map<String, Any?>> = emptyList(),
        callbacks: Map<String, Map<String, Any?>> = emptyMap(),
        data: Map<String, Any?> = emptyMap(),
    ): Map<String, Any?> = buildMap {
        if (init != null) put("init", init)
        put("transitions", transitions)
        if (callbacks.isNotEmpty()) put("callbacks", callbacks)
        if (data.isNotEmpty()) put("data", data)
    }

    private fun t(name: String, from: Any? = null, to: Any? = null): Map<String, Any?> =
        buildMap {
            put("name", name)
            if (from != null) put("from", from)
            if (to != null) put("to", to)
        }

    /**
     * Builds a machine with a logging hook for every id and returns it with
     * the log of hooks fired after construction (construction runs the
     * implicit init transition, so the log is reset).
     */
    private fun observed(
        spec: Map<String, Any?>,
        hookIds: List<String>,
        veto: String? = null,
    ): Pair<Machine, MutableList<String>> {
        val fired = mutableListOf<String>()
        val hooks = hookIds.associate { id ->
            id to { _: LifecycleContext ->
                fired.add(id)
                if (id == veto) false else null
            }
        }
        val machine = Machine(spec, hooks)
        fired.clear()
        return machine to fired
    }

    private fun trafficLight(): Machine = Machine(
        spec(
            init = "green",
            transitions = listOf(
                t("warn", "green", "yellow"),
                t("panic", "yellow", "red"),
                t("calm", "red", "yellow"),
                t("clear", "yellow", "green"),
            ),
        )
    )

    // ==================================================================
    // PARITY — behaviour the TS core and the Kotlin engine agree on
    // ==================================================================

    // P01 TS probe: `new SM({init:'green',...}).state === 'green'`
    @Test
    fun p01_stateStartsAtInit() {
        assertEquals("green", trafficLight().state)
    }

    // P02 TS probe: `fsm.is('green')===true`, `fsm.is('yellow')===false`
    //      (ts/test/introspection.test.ts 'is')
    @Test
    fun p02_isComparesTheCurrentState() {
        val machine = trafficLight()
        assertTrue(machine.`is`("green"))
        assertFalse(machine.`is`("yellow"))
    }

    // P03 TS probe: from green, can('warn')=true, can('panic')=false
    //      (ts/test/introspection.test.ts 'can & cannot')
    @Test
    fun p03_canAnswersForTheCurrentState() {
        val machine = trafficLight()
        assertTrue(machine.can("warn"))
        assertFalse(machine.can("panic"))
        assertFalse(machine.can("calm"))
    }

    // P04 TS probe: `fsm.cannot(x) === !fsm.can(x)`
    @Test
    fun p04_cannotIsTheNegationOfCan() {
        val machine = trafficLight()
        assertFalse(machine.cannot("warn"))
        assertTrue(machine.cannot("panic"))
    }

    // P05 TS probe: `fsm.can('jibber')===false`, `fsm.cannot('jabber')===true`,
    //      no crash on an unknown event
    @Test
    fun p05_unknownEventIsNeverAvailableAndNeverCrashes() {
        val machine = trafficLight()
        assertFalse(machine.can("jibber"))
        assertTrue(machine.cannot("jabber"))
    }

    // P06 TS probe: `fsm.warn()` -> state 'yellow', returns true
    @Test
    fun p06_fireMovesTheStateAndReturnsTrue() {
        val machine = trafficLight()
        assertTrue(machine.fire("warn"))
        assertEquals("yellow", machine.state)
    }

    // P07 TS probe (ts/test/errors.test.ts): `fsm.step2()` throws
    //      'transition is invalid in current state' and `fsm.state` stays 'none'
    @Test
    fun p07_invalidTransitionThrowsAndLeavesStateUnchanged() {
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step1", "none", "A"), t("step2", "A", "B")))
        )
        assertFailsWith<InvalidTransition> { machine.fire("step2") }
        assertEquals("none", machine.state)
    }

    // P08 TS probe: the thrown error carries transition='step2', from='none'
    @Test
    fun p08_invalidTransitionCarriesEventAndFromState() {
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step1", "none", "A"), t("step2", "A", "B")))
        )
        val error = assertFailsWith<InvalidTransition> { machine.fire("step2") }
        assertEquals("step2", error.event)
        assertEquals("none", error.fromState)
    }

    // P09 TS probe: `{name:'go',from:'A',to:'specific'}` + `{name:'go',from:'*',to:'wild'}`
    //      from A -> state 'specific' (state-specific mapping wins)
    @Test
    fun p09_stateSpecificMappingWinsOverWildcardWhenFiring() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(t("go", "A", "specific"), t("go", "*", "wild")),
            )
        )
        machine.fire("go")
        assertEquals("specific", machine.state)
    }

    // P10 same spec as P09 but the declaration order reversed: still 'specific'
    @Test
    fun p10_precedenceDoesNotDependOnDeclarationOrder() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(t("go", "*", "wild"), t("go", "A", "specific")),
            )
        )
        machine.fire("go")
        assertEquals("specific", machine.state)
    }

    // P11 TS probe (ts/test/wildcards.test.ts 'wildcard :from allows transition
    //      from any state'): from '*' works from every state
    @Test
    fun p11_wildcardFromIsAvailableFromEveryState() {
        val machine = Machine(
            spec(
                init = "stopped",
                transitions = listOf(
                    t("prepare", "stopped", "ready"),
                    t("start", "ready", "running"),
                    t("stop", "*", "stopped"),
                ),
            )
        )
        assertTrue(machine.can("stop"))
        machine.fire("prepare")
        assertTrue(machine.can("stop"))
        machine.fire("start")
        assertTrue(machine.can("stop"))
        machine.fire("stop")
        assertEquals("stopped", machine.state)
    }

    // P12 TS probe ('missing :from allows transition from any state'): omitting
    //      `from` is equivalent to from:'*'
    @Test
    fun p12_missingFromBehavesLikeWildcard() {
        val machine = Machine(
            spec(
                init = "stopped",
                transitions = listOf(
                    t("prepare", "stopped", "ready"),
                    t("stop", to = "stopped"), // no `from`
                ),
            )
        )
        machine.fire("prepare")
        assertTrue(machine.can("stop"))
        machine.fire("stop")
        assertEquals("stopped", machine.state)
    }

    // P13 TS probe: `{name:'stay',from:'A',to:'*'}` -> fire returns true, state
    //      stays 'A' (ts/test/wildcards.test.ts 'wildcard :to allows no-op')
    @Test
    fun p13_wildcardToIsANoOp() {
        val machine = Machine(spec(init = "A", transitions = listOf(t("stay", "A", "*"))))
        assertTrue(machine.can("stay"))
        assertTrue(machine.fire("stay"))
        assertEquals("A", machine.state)
    }

    // P14 TS probe ('missing :to allows no-op transitions'): omitting `to` is
    //      the same as to:'*'
    @Test
    fun p14_missingToIsANoOp() {
        val machine = Machine(spec(init = "A", transitions = listOf(t("stay", "A"))))
        assertTrue(machine.can("stay"))
        assertTrue(machine.fire("stay"))
        assertEquals("A", machine.state)
    }

    // P15 TS probe (ts/test/issues.test.ts issue #64): from:'*' with no `to`
    //      never changes the state, however many times it fires
    @Test
    fun p15_issue64_doubleWildcardDoesNotChangeState() {
        val machine = Machine(spec(init = "none", transitions = listOf(t("step", "*"))))
        assertEquals("none", machine.state)
        assertTrue(machine.fire("step"))
        assertEquals("none", machine.state)
        assertTrue(machine.fire("step"))
        assertEquals("none", machine.state)
    }

    // P16 TS probe (ts/test/transitions.test.ts 'transitions with multiple from
    //      states'): one event declared from several states
    @Test
    fun p16_multipleFromStates() {
        val machine = Machine(
            spec(
                init = "green",
                transitions = listOf(t("warn", listOf("green", "red"), "yellow")),
            )
        )
        assertTrue(machine.can("warn"))
        machine.fire("warn")
        assertEquals("yellow", machine.state)
        assertFalse(machine.can("warn"))
    }

    // P17 TS probe ('multiple transitions with same name'): the same event name
    //      mapped from different states resolves per state
    @Test
    fun p17_sameEventNameFromMultipleStates() {
        val machine = Machine(
            spec(
                init = "hungry",
                transitions = listOf(
                    t("eat", "hungry", "satisfied"),
                    t("eat", "satisfied", "full"),
                    t("eat", "full", "sick"),
                    t("rest", "*", "hungry"),
                ),
            )
        )
        machine.fire("eat"); assertEquals("satisfied", machine.state)
        machine.fire("eat"); assertEquals("full", machine.state)
        machine.fire("eat"); assertEquals("sick", machine.state)
        assertFalse(machine.can("eat"))
        machine.fire("rest"); assertEquals("hungry", machine.state)
        assertTrue(machine.can("eat"))
    }

    // P18 TS probe (ts/test/transitions.test.ts "transitions that dont change
    //      state, dont trigger enter/leave lifecycle events"): for from == to
    //      only families 1, 2, 5, 10, 11, 12 run — 3, 4, 7, 8, 9 are skipped
    @Test
    fun p18_noOpSkipsTheEnterLeaveFamilies() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeNoop", "onLeaveState", "onLeaveNone",
            "onTransition", "onEnterState", "onEnterNone", "onNone",
            "onAfterTransition", "onAfterNoop", "onNoop",
        )
        val (machine, fired) = observed(
            spec(init = "none", transitions = listOf(t("noop", "none", "none"))),
            hookIds,
        )
        assertTrue(machine.fire("noop"))
        assertEquals("none", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition", "onBeforeNoop", "onTransition",
                "onAfterTransition", "onAfterNoop", "onNoop",
            ),
            fired,
        )
    }

    // P19 TS probe (ts/test/lifecycle.test.ts 'lifecycle events occur in correct
    //      order' + the full 12-slot halt matrix): the fixed queue order
    @Test
    fun p19_fullTwelveSlotLifecycleOrder() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            "onTransition", "onEnterState", "onEnterComplete", "onComplete",
            "onAfterTransition", "onAfterStep", "onStep",
        )
        val (machine, fired) = observed(
            spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
            hookIds,
        )
        assertTrue(machine.fire("step"))
        assertEquals("complete", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
                "onAfterTransition", "onAfterStep", "onStep",
            ),
            fired,
        )
    }

    // P20 TS probe: the 12-slot halt matrix. For every vetoable slot the
    //      transition returns false and no later hook runs.
    @Test
    fun p20_haltAtEverySlotStopsTheQueue() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            "onTransition", "onEnterState", "onEnterComplete", "onComplete",
            "onAfterTransition", "onAfterStep", "onStep",
        )
        // TS halt matrix for none -> complete (observed via node): the slot at
        // which the veto lands is the last hook that runs.
        val expectedRan = mapOf(
            "onBeforeTransition" to listOf("onBeforeTransition"),
            "onBeforeStep" to listOf("onBeforeTransition", "onBeforeStep"),
            "onLeaveState" to listOf("onBeforeTransition", "onBeforeStep", "onLeaveState"),
            "onLeaveNone" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            ),
            "onTransition" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone", "onTransition",
            ),
            "onEnterState" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState",
            ),
            "onEnterComplete" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete",
            ),
            "onComplete" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
            ),
            "onAfterTransition" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
                "onAfterTransition",
            ),
            "onAfterStep" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
                "onAfterTransition", "onAfterStep",
            ),
            "onStep" to listOf(
                "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
                "onAfterTransition", "onAfterStep", "onStep",
            ),
        )
        for ((veto, ran) in expectedRan) {
            val (machine, fired) = observed(
                spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
                hookIds,
                veto = veto,
            )
            assertFalse(machine.fire("step"), "veto at $veto: fire must return false")
            assertEquals(ran, fired, "veto at $veto: hooks that ran")
        }
    }

    // P21 TS probe: halting at slots 1-5 leaves the state at 'none'
    @Test
    fun p21_haltBeforeTheStateChangeKeepsTheState() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone", "onTransition",
        )
        for (veto in hookIds) {
            val (machine, _) = observed(
                spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
                hookIds,
                veto = veto,
            )
            assertFalse(machine.fire("step"))
            assertEquals("none", machine.state, "veto at $veto")
        }
    }

    // P22 TS probe: halting at slots 7-12 leaves the state already at
    //      'complete' (the state change is slot 6)
    @Test
    fun p22_haltAfterTheStateChangeLeavesTheStateChanged() {
        val hookIds = listOf(
            "onEnterState", "onEnterComplete", "onComplete",
            "onAfterTransition", "onAfterStep", "onStep",
        )
        for (veto in hookIds) {
            val (machine, _) = observed(
                spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
                hookIds,
                veto = veto,
            )
            assertFalse(machine.fire("step"))
            assertEquals("complete", machine.state, "veto at $veto")
        }
    }

    // P23 TS probe: a hook returning 0, null or "" does NOT halt; only the
    //      boolean false does (jsm.ts: `else if (result === false)`)
    @Test
    fun p23_onlyTheBooleanFalseHalts() {
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf(
                "onBeforeGo" to { 0 },
                "onLeaveState" to { null },
                "onTransition" to { "" },
            ),
        )
        assertTrue(machine.fire("go"))
        assertEquals("B", machine.state)
    }

    // P24 TS probe: init {name:'boot',from:'booting',to:'complete'} runs the
    //      full lifecycle at construction and ends at 'complete'
    @Test
    fun p24_customInitTransitionRunsItsLifecycleAtConstruction() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeBoot", "onLeaveState", "onLeaveBooting",
            "onTransition", "onEnterState", "onEnterComplete", "onComplete",
            "onAfterTransition", "onAfterBoot",
        )
        val fired = mutableListOf<String>()
        val machine = Machine(
            spec(init = mapOf("name" to "boot", "from" to "booting", "to" to "complete")),
            hooks = hookIds.associateWith { id ->
                { _: LifecycleContext -> fired.add(id) }
            },
        )
        assertEquals("complete", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition", "onBeforeBoot", "onLeaveState", "onLeaveBooting",
                "onTransition", "onEnterState", "onEnterComplete", "onComplete",
                "onAfterTransition", "onAfterBoot",
            ),
            fired,
        )
    }

    // P25 TS probe: for the custom init object form the pseudo-state 'none' is
    //      NOT registered — allStates() is ['booting','complete']
    @Test
    fun p25_customInitTransitionDoesNotRegisterThePseudoState() {
        val machine = Machine(
            spec(init = mapOf("name" to "boot", "from" to "booting", "to" to "complete"))
        )
        assertEquals(listOf("booting", "complete"), machine.allStates())
    }

    // P26 TS probe (ts/test/lifecycle.test.ts): with a plain string init,
    //      construction fires the implicit 'init' transition from 'none'
    @Test
    fun p26_implicitInitTransitionFiresFromThePseudoState() {
        val contexts = mutableListOf<Triple<String, String, String>>()
        val machine = Machine(
            spec(init = "solid", transitions = listOf(t("melt", "solid", "liquid"))),
            hooks = mapOf(
                "onBeforeTransition" to { ctx: LifecycleContext ->
                    contexts.add(Triple(ctx.event, ctx.from, ctx.to))
                },
            ),
        )
        assertEquals("solid", machine.state)
        assertEquals(listOf(Triple("init", "none", "solid")), contexts)
    }

    // P27 TS probe: a hook whose callback family does not list 'init' does not
    //      fire during construction
    @Test
    fun p27_hooksNotListingInitDoNotFireDuringConstruction() {
        val fired = mutableListOf<String>()
        Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf(
                "onBeforeGo" to { _: LifecycleContext -> fired.add("onBeforeGo") },
                "onAfterGo" to { _: LifecycleContext -> fired.add("onAfterGo") },
            ),
        )
        assertEquals(emptyList(), fired)
    }

    // P28 TS probe (spec/examples/lifecycle.json 'data is readable')
    @Test
    fun p28_dataIsReadable() {
        val machine = Machine(
            spec(
                init = "closed",
                transitions = listOf(t("open", "closed", "opened")),
                data = mapOf("author" to "fsm", "version" to 2),
            )
        )
        assertEquals("fsm", machine.data["author"])
        assertEquals(2, machine.data["version"])
    }

    // P29 TS probe: data survives transitions
    @Test
    fun p29_dataSurvivesTransitions() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(t("go", "A", "B")),
                data = mapOf("retries" to 3),
            )
        )
        machine.fire("go")
        assertEquals("B", machine.state)
        assertEquals(3, machine.data["retries"])
    }

    // P30 TS probe (ts/test/util/camelize.test.ts + lifecycle hook ids):
    //      'do-with-dash' -> onBeforeDoWithDash, state 'has-dash' ->
    //      onLeaveHasDash, state 'has_underscore' -> onEnterHasUnderscore
    @Test
    fun p30_hookIdsCamelizeDashesAndUnderscores() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeDoWithDash", "onLeaveState", "onLeaveHasDash",
            "onTransition", "onEnterState", "onEnterHasUnderscore", "onHasUnderscore",
            "onAfterTransition", "onAfterDoWithDash",
        )
        val (machine, fired) = observed(
            spec(
                init = "has-dash",
                transitions = listOf(t("do-with-dash", "has-dash", "has_underscore")),
            ),
            hookIds,
        )
        assertTrue(machine.fire("do-with-dash"))
        assertEquals("has_underscore", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition", "onBeforeDoWithDash", "onLeaveState", "onLeaveHasDash",
                "onTransition", "onEnterState", "onEnterHasUnderscore", "onHasUnderscore",
                "onAfterTransition", "onAfterDoWithDash",
            ),
            fired,
        )
    }

    // P31 TS probe (ts/test/issues.test.ts issue #17): an exception thrown by a
    //      hook is not swallowed — fire propagates it. The hook is attached
    //      with observe() AFTER construction, because a hook attached at
    //      construction also runs during the implicit init transition and would
    //      throw there instead (see P46).
    @Test
    fun p31_exceptionInAHookIsPropagated() {
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step", "none", "complete")))
        )
        machine.observe("onTransition") { _: LifecycleContext -> throw RuntimeException("oops") }

        val error = assertFailsWith<RuntimeException> { machine.fire("step") }
        assertEquals("oops", error.message)
    }

    // P46 TS probe: a hook attached at construction (TS `methods`, Kotlin
    //      constructor `hooks`) is present when the implicit init transition
    //      runs, so an always-family hook (onTransition, family 5) throws
    //      DURING construction. With an explicit init the TS core fires that
    //      transition too and the constructor throws the same way.
    @Test
    fun p46_aConstructionHookCanThrowDuringTheImplicitInitTransition() {
        // TS: new SM({init:'solid',transitions:[...],methods:{onTransition(){throw}}})
        //     -> the constructor throws "oops"
        assertFailsWith<RuntimeException> {
            Machine(
                spec(init = "solid", transitions = listOf(t("melt", "solid", "liquid"))),
                hooks = mapOf("onTransition" to { _: LifecycleContext -> throw RuntimeException("oops") }),
            )
        }
    }

    // P32 TS probe: an exception in a hook AFTER the state change leaves the
    //      state changed (the state change already happened at slot 6) and the
    //      machine is no longer stuck pending — a later fire reports the
    //      transition as invalid, not as pending
    @Test
    fun p32_exceptionAfterTheStateChangeLeavesTheStateChanged() {
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step", "none", "A"))),
            hooks = mapOf("onEnterState" to { _: LifecycleContext -> throw RuntimeException("mid") }),
        )
        assertFailsWith<RuntimeException> { machine.fire("step") }
        assertEquals("A", machine.state)
        assertFalse(machine.can("step"))
        assertFailsWith<InvalidTransition> { machine.fire("step") }
    }

    // P33 TS probe: a state that only ever appears as `to` is registered at
    //      construction ('ghost' is in allStates without ever being a `from`)
    @Test
    fun p33_destinationsOnlyUsedAsToAreRegisteredStates() {
        val machine = Machine(spec(init = "A", transitions = listOf(t("go", "A", "ghost"))))
        assertTrue(machine.allStates().contains("ghost"))
    }

    // P34 TS probe: the wildcard marker '*' is never itself a state
    @Test
    fun p34_wildcardMarkerIsNotAState() {
        val machine = Machine(spec(init = "A", transitions = listOf(t("w", "*", "B"))))
        assertEquals(listOf("A", "B"), machine.allStates())
    }

    // P35 TS probe: transitions() lists the state-specific events plus the
    //      wildcard ones
    @Test
    fun p35_transitionsListsStateSpecificAndWildcardEvents() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("aaa", "A", "B"),
                    t("zzz", "*", "A"),
                    t("mmm", "A", "C"),
                ),
            )
        )
        assertEquals(listOf("aaa", "mmm", "zzz"), machine.transitions())
    }

    // P36 TS probe: an event declared only from OTHER states (no wildcard) is
    //      not available from the current state — can() is false, fire throws.
    //      NOTE: contracts/README.md's prose claims such an event is "still
    //      available" (availability per event name); the TS core does not
    //      implement that claim and the Kotlin engine agrees with the TS core.
    //      See PARITY.md "contract prose vs both engines".
    @Test
    fun p36_eventDeclaredOnlyFromAnotherStateIsNotAvailable() {
        val machine = Machine(
            spec(
                init = "C",
                transitions = listOf(t("go", "A", "X"), t("also", "B", "Y")),
            )
        )
        assertFalse(machine.can("go"))
        assertTrue(machine.cannot("go"))
        assertFailsWith<InvalidTransition> { machine.fire("go") }
        assertEquals("C", machine.state)
    }

    // P37 TS probe: init:'' makes construction throw ('transition is invalid in
    //      current state' — the implicit init transition has no destination)
    @Test
    fun p37_emptyInitStateIsRejectedAtConstruction() {
        assertFailsWith<IllegalArgumentException> {
            Machine(mapOf("init" to "", "transitions" to listOf(t("go", "A", "B"))))
        }
    }

    // P38 TS probe: init {from:'x'} without a name throws at construction
    @Test
    fun p38_customInitWithoutANameIsRejected() {
        assertFailsWith<IllegalArgumentException> {
            Machine(mapOf("init" to mapOf("from" to "booting"), "transitions" to emptyList<Map<String, Any?>>()))
        }
    }

    // P39 TS probe: an empty transitions list still yields the init state
    @Test
    fun p39_emptyTransitionList() {
        val machine = Machine(spec(init = "A"))
        assertEquals("A", machine.state)
        assertEquals(listOf("A"), machine.allStates())
        assertEquals(emptyList(), machine.allTransitions())
        assertEquals(emptyList(), machine.transitions())
        assertFalse(machine.can("anything"))
    }

    // P40 TS probe: a lifecycle callback registered through the spec's
    //      `callbacks` map fires for the events its target lists, and stays
    //      silent for the others (contract v2 registration, not observe())
    @Test
    fun p40_specCallbacksRegisterHooksPerEvent() {
        val fired = mutableListOf<String>()
        val machine = Machine(
            spec(
                init = "closed",
                transitions = listOf(
                    t("open", "closed", "opened"),
                    t("close", "opened", "closed"),
                ),
                callbacks = mapOf(
                    "onBefore" to mapOf("*" to "open"),
                    "onEnter" to mapOf("opened" to "open"),
                    "onState" to mapOf("opened" to "open"),
                ),
            )
        )
        machine.observe("onBeforeOpen") { _: LifecycleContext -> fired.add("onBeforeOpen") }
        machine.observe("onEnterOpened") { _: LifecycleContext -> fired.add("onEnterOpened") }
        machine.observe("onOpened") { _: LifecycleContext -> fired.add("onOpened") }
        machine.observe("onBeforeClose") { _: LifecycleContext -> fired.add("onBeforeClose") }

        machine.fire("open")
        // 'onBefore' lists only "open", so onBeforeClose must not have run
        assertEquals(listOf("onBeforeOpen", "onEnterOpened", "onOpened"), fired)
    }

    // P41 TS probe: camelize lowercases a single ALL-CAPS word —
    //      camelize('GO') === 'go', so the hook id is 'onBeforeGo'. The Kotlin
    //      cap() takes the same path (single word, first char not lowercase ->
    //      lowercase the whole word, then capitalise the first letter).
    @Test
    fun p41_singleWordAllCapsEventCamelizesToLowercaseTail() {
        val fired = mutableListOf<String>()
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("GO", "A", "B"))),
            hooks = mapOf(
                // the TS hook id for event 'GO'
                "onBeforeGo" to { _: LifecycleContext -> fired.add("onBeforeGo") },
                "onAfterGo" to { _: LifecycleContext -> fired.add("onAfterGo") },
                "onGo" to { _: LifecycleContext -> fired.add("onGo") },
                // the raw name would be a different id
                "onBeforeGO" to { _: LifecycleContext -> fired.add("onBeforeGO") },
            ),
        )
        machine.fire("GO")
        assertEquals(listOf("onBeforeGo", "onAfterGo", "onGo"), fired)
    }

    // P42 TS probe: camelize('a_b') === 'aB' and camelize.prepended capitalises
    //      the first letter, so the hook id is 'onBeforeAB' — not 'onBeforeAb'.
    //      The Kotlin cap() derives the same id (D13, now corrected: cap()
    //      replicates camelize exactly, tail included).
    @Test
    fun p42_twoLetterLowercaseEventCamelizes() {
        val fired = mutableListOf<String>()
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("a_b", "A", "B"))),
            hooks = mapOf(
                // TS camelize.prepended('onBefore','a_b') === 'onBeforeAB'
                "onBeforeAB" to { _: LifecycleContext -> fired.add("onBeforeAB") },
                "onBeforeAb" to { _: LifecycleContext -> fired.add("onBeforeAb") },
            ),
        )
        machine.fire("a_b")
        assertEquals(listOf("onBeforeAB"), fired)
    }

    // P43 TS probe: the init state is registered as a state even when it never
    //      appears as a `from` (config.ts configureInitTransition ->
    //      mapTransition -> addState). init:'ZZZ' with from:'A' gives
    //      allStates() === ['none','ZZZ','A','B'].
    @Test
    fun p43_initStateIsRegisteredEvenWhenNeverDeclaredAsFrom() {
        val machine = Machine(
            spec(init = "ZZZ", transitions = listOf(t("go", "A", "B")))
        )
        // Kotlin registers the init state (minus the 'none' pseudo-state, D02)
        assertTrue(machine.allStates().contains("ZZZ"))
        assertEquals(listOf("A", "B", "ZZZ"), machine.allStates())
    }

    // P44 TS probe: an init state that is only ever a destination is also
    //      registered ('START' appears in allStates but has no transitions)
    @Test
    fun p44_initStateOnlyUsedAsToIsStillRegistered() {
        val machine = Machine(
            spec(init = "START", transitions = listOf(t("go", "A", "START")))
        )
        assertEquals("START", machine.state)
        assertTrue(machine.allStates().contains("START"))
        assertEquals(emptyList(), machine.transitions())
        assertFalse(machine.can("go"))
    }

    // P45 TS probe: the wildcard marker is not registered as a state, and a
    //      wildcard-only machine still lists its declared states
    @Test
    fun p45_wildcardOnlyMachineRegistersDeclaredStates() {
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("w", "*", "B"), t("x", "*", "C")))
        )
        assertEquals(listOf("A", "B", "C"), machine.allStates())
    }

    // ==================================================================
    // DIVERGENCE — genuine differences between the TS core and the Kotlin
    // engine. Each test pins the Kotlin engine's ACTUAL behaviour and records
    // the TS evidence. These are NOT corrections.
    // ==================================================================

    // D01 — introspection ordering and duplicates.
    //   TS  (node): {name:'zeta',from:'A',to:'B'}, {name:'alpha',from:'A',to:'C'},
    //               {name:'mid',from:'*',to:'A'}, {name:'zeta',from:'*',to:'A'}
    //               -> transitions() === ["zeta","alpha","mid","zeta"]
    //                  (declaration order, NOT sorted, and "zeta" TWICE because
    //                  the state-specific and the wildcard entries are separate
    //                  keys concatenated by transitionsFor)
    //   KT  : sorted() + set union, so the duplicate collapses.
    //   contracts/README.md v2 mandates "sorted" for transitions()/allStates()/
    //   allTransitions(); the Kotlin engine follows the written contract, the
    //   TS core does not.
    @Test
    fun d01_transitionsAreSortedAndDeduplicatedInKotlin() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("zeta", "A", "B"),
                    t("alpha", "A", "C"),
                    t("mid", "*", "A"),
                    t("zeta", "*", "A"),
                ),
            )
        )
        // Kotlin: sorted, deduplicated
        assertEquals(listOf("alpha", "mid", "zeta"), machine.transitions())
        // TS would return ["zeta","alpha","mid","zeta"]
    }

    // D02 — allStates() and the 'none' pseudo-state.
    //   TS  (node): new SM({init:'green',transitions:[warn green->yellow, ...]})
    //               .allStates() === ["none","green","yellow","red","done"]
    //   KT  : ["done","green","red","yellow"] — 'none' absent, and sorted.
    //   Documented parity decision in kotlin/README.md ("the Kotlin port starts
    //   from the declared states").
    @Test
    fun d02_kotlinAllStatesOmitsTheNonePseudoState() {
        val machine = trafficLight().let {
            Machine(
                spec(
                    init = "green",
                    transitions = listOf(
                        t("warn", "green", "yellow"),
                        t("panic", "yellow", "red"),
                        t("calm", "red", "yellow"),
                        t("clear", "yellow", "green"),
                        t("finish", "green", "done"),
                    ),
                )
            )
        }
        // Kotlin: no 'none'
        assertEquals(listOf("done", "green", "red", "yellow"), machine.allStates())
        // TS would return ["none","green","yellow","red","done"]
    }

    // D03 — allTransitions() and the implicit 'init' event.
    //   TS  (node): .allTransitions() === ["init","warn","panic","calm","clear","finish"]
    //               (declaration order, and the implicit init entry is included)
    //   KT  : ["calm","clear","finish","panic","warn"] — no 'init', sorted.
    //   Documented parity decision in kotlin/README.md.
    @Test
    fun d03_kotlinAllTransitionsOmitsTheImplicitInitEvent() {
        val machine = Machine(
            spec(
                init = "green",
                transitions = listOf(
                    t("warn", "green", "yellow"),
                    t("panic", "yellow", "red"),
                    t("calm", "red", "yellow"),
                    t("clear", "yellow", "green"),
                    t("finish", "green", "done"),
                ),
            )
        )
        assertEquals(listOf("calm", "clear", "finish", "panic", "warn"), machine.allTransitions())
        // TS would return ["init","warn","panic","calm","clear","finish"]
    }

    // D04 — LifecycleContext.event.
    //   TS  (node): onBeforeGo receives a context with event==='onBeforeGo'
    //               (jsm.ts sets args[0].event = <hook id> before each slot) and
    //               transition==='go'.
    //   KT  : LifecycleContext.event is the EVENT being fired ('go'), with
    //         transition also 'go'.
    //   contracts/README.md says "event/transition = the event being fired", so
    //   the Kotlin engine matches the written contract and the TS core does not.
    @Test
    fun d04_lifecycleContextEventIsTheEventNotTheHookId() {
        val seen = mutableListOf<LifecycleContext>()
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf("onBeforeGo" to { ctx: LifecycleContext -> seen.add(ctx) }),
        )
        machine.fire("go")
        assertEquals(1, seen.size)
        // Kotlin: event == the fired event
        assertEquals("go", seen[0].event)
        assertEquals("go", seen[0].transition)
        // TS would report event === "onBeforeGo"
    }

    // D05 — can() during a lifecycle hook. CORRECTED (parity):
    //   TS  (node probe against dist/cjs, re-run before the fix): inside
    //       onBeforeGo, can('go') === false and _fsm.isPending() === true;
    //       cannot('go') === true; and inside an INIT hook can() is also
    //       false with isPending() === true (jsm.ts can() short-circuits on
    //       isPending(); ts/test/introspection.test.ts 'can is always false
    //       during lifecycle events').
    //   KT  : Machine now carries a `pending` flag set around the whole
    //         lifecycle queue (jsm.ts beginTransit/endTransit/failTransit),
    //         so can()/cannot() answer with the TS semantics.
    @Test
    fun d05_canIsFalseDuringALifecycleHook() {
        lateinit var machine: Machine
        val seen = mutableListOf<Boolean>()
        machine = Machine(
            spec(init = "none", transitions = listOf(t("go", "none", "A"))),
            hooks = mapOf(
                "onBeforeGo" to { _: LifecycleContext -> seen.add(machine.can("go")) },
            ),
        )
        machine.fire("go")
        // Parity: can() is false while the lifecycle queue runs
        assertEquals(listOf(false), seen)

        // The TS probe also observed can() === false inside an INIT hook
        // (isPending() true during construction). In Kotlin the construction
        // hook cannot capture the machine reference (it runs before the
        // constructor returns), but the init transition runs through the
        // SAME runLifecycle that holds the pending flag for its whole queue,
        // so the flag is set there too — the d07/d08 tests exercise the
        // init lifecycle with the pending flag held.
    }

    // D06 — reentrant fire during a lifecycle hook. CORRECTED (parity):
    //   TS  (node probe against dist/cjs, re-run before the fix): calling
    //       fsm.other() from inside onBeforeStep throws "transition is
    //       invalid while previous transition is still in progress" (jsm.ts
    //       onPendingTransition). CAUGHT inside the hook, the outer
    //       transition still completes and the machine ends at 'A'.
    //       UNCAUGHT, it propagates through the outer call: state stays
    //       'none' and the machine is usable again afterwards
    //       (isPending() false, can('other') true).
    //   KT  : Machine.fire() throws PendingTransition (the engine's idiom: a
    //         dedicated exception per fire-time failure, next to
    //         InvalidTransition) with the TS message; the runLifecycle
    //         `finally` clears the pending flag even when it propagates.
    @Test
    fun d06_reentrantFireThrowsPendingTransition() {
        val nested = mutableListOf<Result<Boolean>>()
        lateinit var machine: Machine
        machine = Machine(
            spec(
                init = "none",
                transitions = listOf(t("step", "none", "A"), t("other", "*", "X")),
            ),
            hooks = mapOf(
                "onBeforeStep" to { _: LifecycleContext ->
                    nested.add(runCatching { machine.fire("other") })
                },
            ),
        )
        val outer = machine.fire("step")
        // Parity: the nested fire throws PendingTransition (TS message
        // 'transition is invalid while previous transition is still in
        // progress'), the outer transition still completes when it is caught
        assertTrue(outer)
        assertEquals(1, nested.size)
        val error = nested[0].exceptionOrNull()
        assertTrue(error is PendingTransition, "nested fire must throw PendingTransition, got $error")
        assertEquals(
            "transition is invalid while previous transition is still in progress",
            error?.message,
        )
        assertEquals("A", machine.state)
        // machine usable again: the finally in runLifecycle cleared pending
        assertTrue(machine.can("other"))
        assertFalse(machine.can("step"))

        // UNCAUGHT nested fire: propagates through the outer call and the
        // state stays at the pseudo-state (TS probe: state 'none'), pending
        // cleared so the machine is usable afterwards.
        lateinit var uncaught: Machine
        uncaught = Machine(
            spec(
                init = "none",
                transitions = listOf(t("step", "none", "A"), t("other", "*", "X")),
            ),
            hooks = mapOf(
                "onBeforeStep" to { _: LifecycleContext -> uncaught.fire("other") },
            ),
        )
        assertFailsWith<PendingTransition> { uncaught.fire("step") }
        assertEquals("none", uncaught.state)
        assertTrue(uncaught.can("other"))
    }

    // D07 — a halted implicit init transition. CORRECTED (parity):
    //   TS  (node probe against dist/cjs, re-run before the fix): init:'A'
    //       with onBeforeTransition returning false leaves state === 'none'
    //       — the state change (doTransit, slot 6) never ran, so the machine
    //       sits at the pseudo-state. A veto at a LATER slot (onEnterState)
    //       leaves the state at 'A' — slot 6 already ran.
    //   KT  : Machine now starts the string init at the pseudo-state and lets
    //         the init lifecycle's slot 6 move it, exactly like the TS core
    //         (jsm.ts constructor: state = config.init.from; doTransit is the
    //         slot-6 observer).
    @Test
    fun d07_vetoedInitTransitionLeavesTheStateAtThePseudoState() {
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf("onBeforeTransition" to { false }),
        )
        // Parity: the veto lands before slot 6, state stays at the
        // pre-init pseudo-state
        assertEquals("none", machine.state)

        // A veto at a later slot leaves the state at the init state: slot 6
        // (the state change) already ran (TS probe: onEnterState veto -> 'A')
        val later = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf("onEnterState" to { false }),
        )
        assertEquals("A", later.state)
    }

    // D08 — a halted custom init transition. CORRECTED (parity):
    //   TS  (node probe against dist/cjs, re-run before the fix):
    //       init {name:'boot',from:'booting',to:'complete'} with
    //       onBeforeTransition returning false leaves state === 'booting'
    //       (the `from` — the pre-init state); init {name:'boot',to:'A'}
    //       (no `from`) leaves state === 'none'; a veto at a later slot
    //       (onEnterState) leaves the state at 'complete' (slot 6 ran).
    //   KT  : Machine now starts the custom init at its `from` (or the
    //         pseudo-state) and lets the init lifecycle's slot 6 move it;
    //         the halted state is the pre-init value, as in the TS core.
    @Test
    fun d08_vetoedCustomInitTransitionLeavesTheStateAtItsFrom() {
        val machine = Machine(
            spec(init = mapOf("name" to "boot", "from" to "booting", "to" to "complete")),
            hooks = mapOf("onBeforeTransition" to { false }),
        )
        // Parity: the veto lands before slot 6, state stays at `from`
        assertEquals("booting", machine.state)

        // No `from`: the pre-init value is the pseudo-state 'none'
        // (TS probe: {name:'boot',to:'A'} halted -> 'none')
        val noFrom = Machine(
            spec(init = mapOf("name" to "boot", "to" to "A")),
            hooks = mapOf("onBeforeTransition" to { false }),
        )
        assertEquals("none", noFrom.state)

        // A veto at a later slot leaves the state at the destination: slot 6
        // already ran (TS probe: onEnterState veto -> 'complete')
        val later = Machine(
            spec(init = mapOf("name" to "boot", "from" to "booting", "to" to "complete")),
            hooks = mapOf("onEnterState" to { false }),
        )
        assertEquals("complete", later.state)
    }

    // D09 — custom init object with only `from` (no `to`).
    //   TS  (node): init {name:'boot',from:'booting'} throws
    //               "transition is invalid in current state" — the resolved
    //               destination is undefined, which transit() rejects.
    //   KT  : `to` defaults to "" and the machine ends up in the empty-string
    //         state instead of failing.
    @Test
    fun d09_kotlinAcceptsACustomInitWithoutATo() {
        val machine = Machine(
            spec(init = mapOf("name" to "boot", "from" to "booting"))
        )
        // Kotlin: no error; state is the empty string
        assertEquals("", machine.state)
        // TS would throw "transition is invalid in current state"
    }

    // D10 — `to` as the empty string.
    //   TS  (node): {name:'go',from:'A',to:''} — config.ts does
    //               `transition.to || wildcard`, and '' is falsy, so the
    //               transition becomes a no-op: fire returns true and the state
    //               stays 'A'; '' is never registered as a state.
    //   KT  : `transition["to"] as? String ?: WILDCARD` keeps '', registers ''
    //         as a state and moves the machine into it.
    //   Out of schema (machine.schema.json requires minLength 1 for `to`).
    @Test
    fun d10_kotlinTreatsAnEmptyToAsARealDestinationState() {
        val machine = Machine(spec(init = "A", transitions = listOf(t("go", "A", ""))))
        assertTrue(machine.fire("go"))
        // Kotlin: moved into the empty-string state
        assertEquals("", machine.state)
        assertTrue(machine.allStates().contains(""))
        // TS would keep state === "A" and not register ""
    }

    // D11 — an empty `from` list.
    //   TS  (node): {name:'go',from:[],to:'B'} registers nothing and is
    //               accepted: can('go') === false, state 'A'.
    //   KT  : `require(froms.isNotEmpty())` rejects it at construction with
    //         IllegalArgumentException ("fsm: transition go: from list is
    //         empty"). Note the README documents this case as
    //         IllegalStateException, so the README is wrong about the type —
    //         `require` throws IllegalArgumentException.
    //   Out of schema (machine.schema.json requires minItems 1 for `from`), so
    //   this is a spec-invalid input either way.
    @Test
    fun d11_kotlinRejectsAnEmptyFromList() {
        assertFailsWith<IllegalArgumentException> {
            Machine(spec(init = "A", transitions = listOf(t("go", emptyList<String>(), "B"))))
        }
        // TS would construct the machine and report can('go') === false
    }

    // D12 — reserved transition names.
    //   TS  (node): names 'state','is','can','observe','transitions','toString',
    //               'constructor','valueOf','hasOwnProperty','allStates',
    //               'allTransitions','onInvalidTransition','prototype' are
    //               rejected with `transition name "<n>" is reserved`
    //               (config.ts RESERVED_NAMES) because transition names become
    //               instance methods.
    //   KT  : there is no dynamic method dispatch — the engine reads a spec map
    //         and exposes fire(event) — so no name can collide and none is
    //         rejected.
    @Test
    fun d12_kotlinAcceptsTransitionNamesTheTsCoreReserves() {
        for (name in listOf("state", "is", "can", "observe", "transitions", "toString", "valueOf")) {
            val machine = Machine(spec(init = "A", transitions = listOf(t(name, "A", "B"))))
            assertTrue(machine.can(name), "$name should be available in Kotlin")
            machine.fire(name)
            assertEquals("B", machine.state, "$name should fire in Kotlin")
        }
        // TS would throw `transition name "<name>" is reserved` for each
    }

    // D13 — camelize of a mixed-case multi-word target. CORRECTED (parity):
    //   TS  (node probe against dist/cjs): camelize lowercases the tail of
    //       every word after the first —
    //       camelize('has_UPPER') === 'hasUpper' -> hook id 'onBeforeHasUpper'
    //       (camelize.prepended), camelize('WORD_with_CASE') === 'wordWithCase'
    //       -> 'onBeforeWordWithCase'.
    //   KT  : Machine.cap() now replicates ts/src/util/camelize.ts exactly, so
    //       the TS hook id is the one that fires — the engines agree.
    //   Schema-valid input: machine.schema.json allows ^[A-Za-z][A-Za-z0-9_]*$.
    @Test
    fun d13_kotlinCamelizeLowersTheTailOfCamelizedWords() {
        val fired = mutableListOf<String>()
        // The TS hook id for event 'has_UPPER' is 'onBeforeHasUpper' (TS probe:
        // camelize.prepended('onBefore','has_UPPER') === 'onBeforeHasUpper');
        // the Kotlin engine now derives the same id.
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("has_UPPER", "A", "B"))),
            hooks = mapOf(
                "onBeforeHasUpper" to { _: LifecycleContext -> fired.add("onBeforeHasUpper") },
                "onBeforeHasUPPER" to { _: LifecycleContext -> fired.add("onBeforeHasUPPER") },
            ),
        )
        machine.fire("has_UPPER")
        // Parity: the TS id fires, the raw-caps id does not
        assertEquals(listOf("onBeforeHasUpper"), fired)

        // Second probe: event 'WORD_with_CASE' -> 'onBeforeWordWithCase'
        val fired2 = mutableListOf<String>()
        val machine2 = Machine(
            spec(init = "A", transitions = listOf(t("WORD_with_CASE", "A", "B"))),
            hooks = mapOf(
                "onBeforeWordWithCase" to { _: LifecycleContext -> fired2.add("onBeforeWordWithCase") },
                "onBeforeWORDWithCASE" to { _: LifecycleContext -> fired2.add("onBeforeWORDWithCASE") },
            ),
        )
        machine2.fire("WORD_with_CASE")
        assertEquals(listOf("onBeforeWordWithCase"), fired2)
    }

    // D14 — several observers on the same hook id. CORRECTED (parity):
    //   TS  (node probe against dist/cjs, re-run before the fix):
    //       observe('onBeforeGo', a) then observe('onBeforeGo', b) keeps
    //       BOTH; both run in attach order ["first","second"]; a `false`
    //       from the first halts the queue before the second runs (go()
    //       returns false, state stays 'A'); observers on DIFFERENT ids
    //       interleave per SLOT, not per attach order (['a1','a2','t1','t2']
    //       for slots before + transition).
    //   KT  : observers are now a per-id LIST appended by observe(); the
    //         queue runs all of them in attach order and the first `false`
    //         halts.
    @Test
    fun d14_observeAccumulatesObserversOnTheSameId() {
        val fired = mutableListOf<String>()
        val machine = Machine(spec(init = "A", transitions = listOf(t("go", "A", "B"))))
        machine.observe("onBeforeGo") { _: LifecycleContext -> fired.add("first") }
        machine.observe("onBeforeGo") { _: LifecycleContext -> fired.add("second") }
        machine.fire("go")
        // Parity: both observers run, in attach order
        assertEquals(listOf("first", "second"), fired)
        assertEquals("B", machine.state)

        // a `false` from the first halts before the second runs (TS probe)
        val halted = mutableListOf<String>()
        val machine2 = Machine(spec(init = "A", transitions = listOf(t("go", "A", "B"))))
        machine2.observe("onBeforeGo") { _: LifecycleContext -> halted.add("first"); false }
        machine2.observe("onBeforeGo") { _: LifecycleContext -> halted.add("second") }
        assertFalse(machine2.fire("go"))
        assertEquals(listOf("first"), halted)
        assertEquals("A", machine2.state)

        // observers on different ids run per SLOT, not per attach order
        val order = mutableListOf<String>()
        val machine3 = Machine(spec(init = "A", transitions = listOf(t("go", "A", "B"))))
        machine3.observe("onTransition") { _: LifecycleContext -> order.add("t1") }
        machine3.observe("onTransition") { _: LifecycleContext -> order.add("t2") }
        machine3.observe("onBeforeGo") { _: LifecycleContext -> order.add("a1") }
        machine3.fire("go")
        assertEquals(listOf("a1", "t1", "t2"), order)
    }

    // D15 — omitting `init` entirely.
    //   TS  (node): new SM({transitions:[{name:'go',from:'none',to:'B'}]})
    //               -> state === 'none', allStates() === ['none','B']
    //               (config.ts falls back to defaults.init.from === 'none')
    //   KT  : parseInit(null) hits `error("fsm: init must be a state name or a
    //         transition object")` — construction fails.
    //   Out of schema (machine.schema.json requires `init`).
    @Test
    fun d15_kotlinRequiresAnExplicitInit() {
        assertFailsWith<IllegalStateException> {
            Machine(mapOf("transitions" to listOf(t("go", "none", "B"))))
        }
        // TS would construct with state === "none"
    }

    // D16 — `data` in a non-object shape.
    //   TS  (node): data as a function is CALLED and its result mixed in
    //               (config.ts configureData); data as an array is mixed in as
    //               indexed properties; any other shape yields {}.
    //   KT  : `spec["data"] as? Map<String, Any?> ?: emptyMap()` — a function,
    //         an array or a string is silently dropped and data is empty.
    //   Out of schema (machine.schema.json types `data` as an object).
    @Test
    fun d16_kotlinDropsNonObjectData() {
        val machine = Machine(
            mapOf(
                "init" to "A",
                "transitions" to listOf(t("go", "A", "B")),
                "data" to listOf(1, 2),
            )
        )
        // Kotlin: the array is dropped
        assertEquals(emptyMap(), machine.data)
        // TS would mix the array onto the machine instance
    }

    // D17 — direct state assignment.
    //   TS  (node): `fsm.state = 'X'` throws 'use transitions to change state'
    //               (app.ts setter).
    //   KT  : `state` has a `private set`, so the assignment is a compile-time
    //         error — there is no runtime failure to observe.
    //   Not testable at runtime by design; recorded here for completeness.
    @Test
    fun d17_stateIsWriteProtectedAtCompileTimeInKotlin() {
        val machine = trafficLight()
        // The engine only ever changes state through fire(); the Kotlin
        // `private set` makes external assignment impossible to compile, so the
        // TS runtime guard has no Kotlin counterpart.
        assertEquals("green", machine.state)
    }

    // D19 — the value fire() returns when hooks return non-boolean values.
    //   TS  (node): with onBeforeGo returning 42 on a state-CHANGING
    //               transition (A -> B), fsm.go() returns 42 — observeEvents
    //               threads the last observer's return value into
    //               endTransit(previousResult) (jsm.ts), so fire() leaks the
    //               hook's value. With TWO hooks returning 1 then null, fire()
    //               returns null. On a no-op transition (A -> '*') it returns
    //               7. Only a `false` return short-circuits to a real false.
    //   KT  : runLifecycle returns the hard-coded Boolean `true` once the queue
    //         is exhausted and `false` on halt, so fire() always honours the
    //         documented Boolean contract.
    //   contracts/README.md and jsm.ts's own doc comment both promise a boolean
    //   outcome, so the TS core violates its documented contract here and the
    //   Kotlin engine does not. Kotlin is the stricter reading.
    @Test
    fun d19_kotlinFireAlwaysReturnsABoolean() {
        // state-changing transition with a hook returning a non-boolean value
        val machine = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf("onBeforeGo" to { 42 }),
        )
        val result = machine.fire("go")
        // Kotlin: a strict Boolean, unaffected by the hook's return value
        assertTrue(result)
        assertEquals("B", machine.state)
        // TS would return 42 (typeof 'number')

        // two hooks: TS threads the LAST return value through the queue
        val machine2 = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "B"))),
            hooks = mapOf(
                "onBeforeGo" to { 1 },
                "onTransition" to { "str" },
                "onAfterGo" to { null },
            ),
        )
        val result2 = machine2.fire("go")
        assertTrue(result2)
        assertEquals("B", machine2.state)
        // TS would return null

        // no-op transition: TS returns the hook's value too
        val machine3 = Machine(
            spec(init = "A", transitions = listOf(t("go", "A", "*"))),
            hooks = mapOf("onBeforeGo" to { 7 }),
        )
        assertTrue(machine3.fire("go"))
        assertEquals("A", machine3.state)
        // TS would return 7
    }

    // D18 — the array form of is(). CORRECTED (parity):
    //   TS  (node probe against dist/cjs): fsm.is(['green','red']) === true,
    //       fsm.is(['yellow','red']) === false (jsm.ts is()).
    //   KT  : Machine now exposes the `is(targets: List<String>)` overload
    //       (membership), matching the TS core — SUITE.md tier 1 lists `is`
    //       as portable, and the array form is now covered.
    @Test
    fun d18_kotlinIsAcceptsArrayMembership() {
        val machine = trafficLight()
        // string form (unchanged)
        assertTrue(machine.`is`("green"))
        assertFalse(machine.`is`("yellow"))
        // array membership — parity with the TS core
        assertTrue(machine.`is`(listOf("green", "red")))
        assertFalse(machine.`is`(listOf("yellow", "red")))
        // edge cases, mirroring TS semantics (membership in the list)
        assertFalse(machine.`is`(emptyList()))
        assertTrue(machine.`is`(listOf("yellow", "green")))
    }
}
