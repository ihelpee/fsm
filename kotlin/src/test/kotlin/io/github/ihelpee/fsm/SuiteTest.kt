package io.github.ihelpee.fsm

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Portable suite (contracts/SUITE.md, tier 1): the same behaviour tests as
 * the TypeScript origin suite (ts/test/), written idiomatically in Kotlin.
 *
 * TypeScript-only features (factory/apply, `observe()` dynamic attachment
 * semantics beyond halt, async lifecycle, conditional destinations,
 * prototype-pollution guards, `observeUnchangedState`, `is([...])` array
 * form, reentrancy/pending-transition errors) are documented in SUITE.md as
 * skipped elsewhere; they are not ported here.
 */
class SuiteTest {

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------

    private fun spec(
        init: Any? = null,
        transitions: List<Map<String, Any?>>,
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

    /**
     * Builds a machine with a logging hook for every id (parity with the TS
     * suite, where methods are registered before construction) and returns
     * it together with the log of hooks fired after construction.
     */
    private fun observed(
        spec: Map<String, Any?>,
        hookIds: List<String>,
        veto: String? = null,
    ): Pair<Machine, MutableList<String>> {
        val fired = mutableListOf<String>()
        val hooks = hookIds.associate { id ->
            id to { ctx: LifecycleContext ->
                fired.add("$id(${ctx.event},${ctx.from},${ctx.to})")
                if (id == veto) false else null
            }
        }
        val machine = Machine(spec, hooks)
        fired.clear() // construction may fire the init transition
        return machine to fired
    }

    // ------------------------------------------------------------------
    // wildcards (ts/test/wildcards.test.ts)
    // ------------------------------------------------------------------

    @Test
    fun wildcardFromAllowsTransitionFromAnyState() {
        val machine = Machine(
            spec(
                init = "stopped",
                transitions = listOf(
                    t("prepare", "stopped", "ready"),
                    t("start", "ready", "running"),
                    t("resume", "paused", "running"),
                    t("pause", "running", "paused"),
                    t("stop", "*", "stopped"),
                ),
            )
        )

        assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("start"); assertEquals("running", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("start"); assertEquals("running", machine.state)
        machine.fire("pause"); assertEquals("paused", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        // the wildcard event is always listed in transitions()
        assertEquals(listOf("prepare", "stop"), machine.transitions())
        machine.fire("prepare")
        assertEquals(listOf("start", "stop"), machine.transitions())
        machine.fire("start")
        assertEquals(listOf("pause", "stop"), machine.transitions())
        machine.fire("stop")
        assertEquals(listOf("prepare", "stop"), machine.transitions())
    }

    @Test
    fun missingFromAllowsTransitionFromAnyState() {
        val machine = Machine(
            spec(
                init = "stopped",
                transitions = listOf(
                    t("prepare", "stopped", "ready"),
                    t("start", "ready", "running"),
                    t("resume", "paused", "running"),
                    t("pause", "running", "paused"),
                    t("stop", to = "stopped"), // no `from`: any state
                ),
            )
        )

        assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("start"); assertEquals("running", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        machine.fire("prepare"); assertEquals("ready", machine.state)
        machine.fire("start"); assertEquals("running", machine.state)
        machine.fire("pause"); assertEquals("paused", machine.state)
        machine.fire("stop"); assertEquals("stopped", machine.state)

        assertEquals(listOf("prepare", "stop"), machine.transitions())
        machine.fire("prepare")
        assertEquals(listOf("start", "stop"), machine.transitions())
        machine.fire("start")
        assertEquals(listOf("pause", "stop"), machine.transitions())
        machine.fire("stop")
        assertEquals(listOf("prepare", "stop"), machine.transitions())
    }

    @Test
    fun wildcardFromAllowsTransitionToUndeclaredState() {
        // 'mystery' is only ever declared in :to, never in :from
        val machine = Machine(
            spec(
                init = "none",
                transitions = listOf(
                    t("step", "none", "mystery"),
                    t("other", "*", "complete"),
                ),
            )
        )

        assertEquals("none", machine.state)
        assertTrue(machine.can("step"))
        assertTrue(machine.can("other"))

        machine.fire("step")

        assertEquals("mystery", machine.state)
        assertFalse(machine.can("step"))
        assertTrue(machine.can("other"))
    }

    @Test
    fun wildcardToAllowsNoOpTransitions() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("stayA", "A", "*"),
                    t("stayB", "B", "*"),
                    t("noop", "*", "*"),
                    t("step", "A", "B"),
                ),
            )
        )

        assertEquals("A", machine.state)
        assertTrue(machine.can("noop"))
        assertTrue(machine.can("step"))
        assertTrue(machine.can("stayA"))
        assertFalse(machine.can("stayB"))

        machine.fire("stayA"); assertEquals("A", machine.state)
        machine.fire("noop"); assertEquals("A", machine.state)

        machine.fire("step")

        assertEquals("B", machine.state)
        assertTrue(machine.can("noop"))
        assertFalse(machine.can("step"))
        assertFalse(machine.can("stayA"))
        assertTrue(machine.can("stayB"))

        machine.fire("stayB"); assertEquals("B", machine.state)
        machine.fire("noop"); assertEquals("B", machine.state)
    }

    @Test
    fun missingToAllowsNoOpTransitions() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("stayA", "A"), // no `to`: no-op
                    t("stayB", "B"),
                    t("noop", "*"),
                    t("step", "A", "B"),
                ),
            )
        )

        assertEquals("A", machine.state)
        assertTrue(machine.can("noop"))
        assertTrue(machine.can("step"))
        assertTrue(machine.can("stayA"))
        assertFalse(machine.can("stayB"))

        machine.fire("stayA"); assertEquals("A", machine.state)
        machine.fire("noop"); assertEquals("A", machine.state)

        machine.fire("step")

        assertEquals("B", machine.state)
        assertTrue(machine.can("noop"))
        assertFalse(machine.can("step"))
        assertFalse(machine.can("stayA"))
        assertTrue(machine.can("stayB"))

        machine.fire("stayB"); assertEquals("B", machine.state)
        machine.fire("noop"); assertEquals("B", machine.state)
    }

    @Test
    fun noOpTransitionsWithMultipleFromStates() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("step", "A", "B"),
                    t("noop1", listOf("A", "B")), // no `to`: no-op
                    t("noop2", "*"),
                    t("noop3", listOf("A", "B"), "*"),
                    t("noop4", "*", "*"),
                ),
            )
        )

        assertEquals("A", machine.state)
        assertTrue(machine.can("step"))
        assertTrue(machine.can("noop1"))
        assertTrue(machine.can("noop2"))
        assertTrue(machine.can("noop3"))
        assertTrue(machine.can("noop4"))

        machine.fire("noop1"); assertEquals("A", machine.state)
        machine.fire("noop2"); assertEquals("A", machine.state)
        machine.fire("noop3"); assertEquals("A", machine.state)
        machine.fire("noop4"); assertEquals("A", machine.state)

        machine.fire("step")
        assertEquals("B", machine.state)
        assertFalse(machine.can("step"))
        assertTrue(machine.can("noop1"))
        assertTrue(machine.can("noop2"))
        assertTrue(machine.can("noop3"))
        assertTrue(machine.can("noop4"))

        machine.fire("noop1"); assertEquals("B", machine.state)
        machine.fire("noop2"); assertEquals("B", machine.state)
        machine.fire("noop3"); assertEquals("B", machine.state)
        machine.fire("noop4"); assertEquals("B", machine.state)
    }

    // ------------------------------------------------------------------
    // transitions (ts/test/transitions.test.ts, synchronous part)
    // ------------------------------------------------------------------

    @Test
    fun basicTransitionFromStateToState() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("step1", "A", "B"),
                    t("step2", "B", "C"),
                    t("step3", "C", "D"),
                ),
            )
        )

        assertEquals("A", machine.state)
        machine.fire("step1"); assertEquals("B", machine.state)
        machine.fire("step2"); assertEquals("C", machine.state)
        machine.fire("step3"); assertEquals("D", machine.state)
    }

    @Test
    fun multipleTransitionsWithSameName() {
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

        assertEquals("hungry", machine.state)
        assertTrue(machine.can("eat"))
        assertTrue(machine.can("rest"))

        machine.fire("eat")
        assertEquals("satisfied", machine.state)
        assertTrue(machine.can("eat"))

        machine.fire("eat")
        assertEquals("full", machine.state)
        assertTrue(machine.can("eat"))

        machine.fire("eat")
        assertEquals("sick", machine.state)
        assertFalse(machine.can("eat"))
        assertTrue(machine.can("rest"))

        machine.fire("rest")
        assertEquals("hungry", machine.state)
        assertTrue(machine.can("eat"))
    }

    @Test
    fun transitionsWithMultipleFromStates() {
        val machine = Machine(
            spec(
                init = "none",
                transitions = listOf(
                    t("start", "none", "green"),
                    t("warn", listOf("green", "red"), "yellow"),
                    t("panic", listOf("green", "yellow"), "red"),
                    t("clear", listOf("red", "yellow"), "green"),
                ),
            )
        )

        assertEquals(listOf("green", "none", "red", "yellow"), machine.allStates())
        assertEquals(listOf("clear", "panic", "start", "warn"), machine.allTransitions())

        assertEquals("none", machine.state)
        assertTrue(machine.can("start"))
        assertFalse(machine.can("warn"))
        assertFalse(machine.can("panic"))
        assertFalse(machine.can("clear"))
        assertEquals(listOf("start"), machine.transitions())

        machine.fire("start")
        assertEquals("green", machine.state)
        assertFalse(machine.can("start"))
        assertTrue(machine.can("warn"))
        assertTrue(machine.can("panic"))
        assertFalse(machine.can("clear"))
        assertEquals(listOf("panic", "warn"), machine.transitions())

        machine.fire("warn")
        assertEquals("yellow", machine.state)
        assertFalse(machine.can("warn"))
        assertTrue(machine.can("panic"))
        assertTrue(machine.can("clear"))
        assertEquals(listOf("clear", "panic"), machine.transitions())

        machine.fire("panic")
        assertEquals("red", machine.state)
        assertTrue(machine.can("warn"))
        assertFalse(machine.can("panic"))
        assertTrue(machine.can("clear"))
        assertEquals(listOf("clear", "warn"), machine.transitions())

        machine.fire("clear")
        assertEquals("green", machine.state)
        assertFalse(machine.can("start"))
        assertTrue(machine.can("warn"))
        assertTrue(machine.can("panic"))
        assertFalse(machine.can("clear"))
        assertEquals(listOf("panic", "warn"), machine.transitions())
    }

    @Test
    fun noOpTransitionsDoNotTriggerEnterLeaveLifecycle() {
        // Parity with ts/test/transitions.test.ts: a transition with from == to
        // skips the enter/leave hooks (families 3, 4, 7, 8, 9) but still runs
        // the always-hook families.
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeNoop", "onLeaveState", "onLeaveNone",
            "onTransition", "onEnterState", "onEnterNone", "onNone",
            "onAfterTransition", "onAfterNoop", "onNoop",
        )
        val (machine, fired) = observed(
            spec(init = "none", transitions = listOf(t("noop", "none", "none"))),
            hookIds,
        )

        assertEquals("none", machine.state)
        assertEquals(emptyList(), fired)

        assertTrue(machine.fire("noop"))

        assertEquals("none", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(noop,none,none)",
                "onBeforeNoop(noop,none,none)",
                "onTransition(noop,none,none)",
                "onAfterTransition(noop,none,none)",
                "onAfterNoop(noop,none,none)",
                "onNoop(noop,none,none)",
            ),
            fired,
        )
    }

    // ------------------------------------------------------------------
    // lifecycle (ts/test/lifecycle.test.ts, synchronous part)
    // ------------------------------------------------------------------

    @Test
    fun lifecycleEventsOccurInCorrectOrder() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            "onLeaveComplete", "onTransition", "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        )
        val (machine, fired) = observed(
            spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
            hookIds,
        )

        assertEquals("none", machine.state)

        assertTrue(machine.fire("step"))

        assertEquals("complete", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(step,none,complete)",
                "onBeforeStep(step,none,complete)",
                "onLeaveState(step,none,complete)",
                "onLeaveNone(step,none,complete)",
                "onTransition(step,none,complete)",
                "onEnterState(step,none,complete)",
                "onEnterComplete(step,none,complete)",
                "onAfterTransition(step,none,complete)",
                "onAfterStep(step,none,complete)",
            ),
            fired,
        )
    }

    @Test
    fun lifecycleEventsForSameStateTransition() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeNoop", "onLeaveState", "onLeaveNone",
            "onLeaveComplete", "onTransition", "onEnterState", "onEnterNone",
            "onEnterComplete", "onAfterTransition", "onAfterNoop",
        )
        val (machine, fired) = observed(
            spec(init = "none", transitions = listOf(t("noop", "none", "none"))),
            hookIds,
        )

        assertEquals("none", machine.state)

        assertTrue(machine.fire("noop"))

        assertEquals("none", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(noop,none,none)",
                "onBeforeNoop(noop,none,none)",
                "onTransition(noop,none,none)",
                "onAfterTransition(noop,none,none)",
                "onAfterNoop(noop,none,none)",
            ),
            fired,
        )
    }

    @Test
    fun lifecycleEventsUsingShortcutNames() {
        // Parity with ts/test/lifecycle.test.ts: the on<State> (family 9) and
        // on<Event> (family 12) shortcuts fire for the implicit init
        // transition too (state 'solid', event 'init').
        val fired = mutableListOf<String>()
        val hooks = listOf(
            "onNone", "onSolid", "onLiquid", "onGas", "onInit",
            "onMelt", "onFreeze", "onVaporize", "onCondense",
        ).associate { id ->
            id to { ctx: LifecycleContext -> fired.add("$id(${ctx.event},${ctx.from},${ctx.to})") }
        }
        val machine = Machine(
            spec(
                init = "solid",
                transitions = listOf(
                    t("melt", "solid", "liquid"),
                    t("freeze", "liquid", "solid"),
                    t("vaporize", "liquid", "gas"),
                    t("condense", "gas", "liquid"),
                ),
            ),
            hooks = hooks,
        )

        assertEquals("solid", machine.state)
        assertEquals(
            listOf("onSolid(init,none,solid)", "onInit(init,none,solid)"),
            fired,
        )

        fired.clear()
        assertTrue(machine.fire("melt"))
        assertEquals("liquid", machine.state)
        assertEquals(listOf("onLiquid(melt,solid,liquid)", "onMelt(melt,solid,liquid)"), fired)
    }

    @Test
    fun lifecycleEventsAreCancelableWithMultipleHooks() {
        // Parity with ts/test/lifecycle.test.ts 'lifecycle events are
        // cancelable': halting at hook N means hooks 1..N ran and hooks N+1..
        // did not; halts before the state-change step leave the state
        // unchanged, halts after it leave the state already changed.
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
            "onLeaveComplete", "onTransition", "onEnterState", "onEnterComplete",
            "onAfterTransition", "onAfterStep",
        )
        // state after halt + hooks that ran, per vetoed hook
        // (parity with the TS suite's 'lifecycle events are cancelable';
        // note onLeaveComplete never runs on a none -> complete transition)
        val expectations = listOf(
            Triple("onBeforeTransition", "none", listOf("onBeforeTransition")),
            Triple("onBeforeStep", "none", listOf("onBeforeTransition", "onBeforeStep")),
            Triple("onLeaveState", "none", listOf("onBeforeTransition", "onBeforeStep", "onLeaveState")),
            Triple("onLeaveNone", "none", listOf("onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone")),
            Triple(
                "onTransition", "none",
                listOf("onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone", "onTransition"),
            ),
            Triple(
                "onEnterState", "complete",
                listOf(
                    "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                    "onTransition", "onEnterState",
                ),
            ),
            Triple(
                "onEnterComplete", "complete",
                listOf(
                    "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                    "onTransition", "onEnterState", "onEnterComplete",
                ),
            ),
            Triple(
                "onAfterTransition", "complete",
                listOf(
                    "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                    "onTransition", "onEnterState", "onEnterComplete", "onAfterTransition",
                ),
            ),
            Triple(
                "onAfterStep", "complete",
                listOf(
                    "onBeforeTransition", "onBeforeStep", "onLeaveState", "onLeaveNone",
                    "onTransition", "onEnterState", "onEnterComplete",
                    "onAfterTransition", "onAfterStep",
                ),
            ),
        )

        for ((veto, expectedState, ran) in expectations) {
            val (machine, fired) = observed(
                spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
                hookIds,
                veto = veto,
            )

            assertEquals("none", machine.state, "veto at $veto")

            assertFalse(machine.fire("step"), "veto at $veto: fire must return false")

            assertEquals(expectedState, machine.state, "veto at $veto: state")
            assertEquals(ran, fired.map { it.substringBefore("(") }, "veto at $veto: hooks run")
        }
    }

    @Test
    fun lifecycleEventsForTransitionsWithMultipleFromOrToStates() {
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeEat", "onBeforeRest", "onLeaveState",
            "onLeaveHungry", "onLeaveSatisfied", "onLeaveFull", "onTransition",
            "onEnterState", "onEnterHungry", "onEnterSatisfied", "onEnterFull",
            "onAfterTransition", "onAfterEat", "onAfterRest",
        )
        val (machine, fired) = observed(
            spec(
                init = "hungry",
                transitions = listOf(
                    t("eat", "hungry", "satisfied"),
                    t("eat", "satisfied", "full"),
                    t("rest", listOf("satisfied", "full"), "hungry"),
                ),
            ),
            hookIds,
        )

        assertEquals("hungry", machine.state)

        assertTrue(machine.fire("eat"))
        assertEquals("satisfied", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(eat,hungry,satisfied)",
                "onBeforeEat(eat,hungry,satisfied)",
                "onLeaveState(eat,hungry,satisfied)",
                "onLeaveHungry(eat,hungry,satisfied)",
                "onTransition(eat,hungry,satisfied)",
                "onEnterState(eat,hungry,satisfied)",
                "onEnterSatisfied(eat,hungry,satisfied)",
                "onAfterTransition(eat,hungry,satisfied)",
                "onAfterEat(eat,hungry,satisfied)",
            ),
            fired,
        )

        fired.clear()
        assertTrue(machine.fire("eat"))
        assertEquals("full", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(eat,satisfied,full)",
                "onBeforeEat(eat,satisfied,full)",
                "onLeaveState(eat,satisfied,full)",
                "onLeaveSatisfied(eat,satisfied,full)",
                "onTransition(eat,satisfied,full)",
                "onEnterState(eat,satisfied,full)",
                "onEnterFull(eat,satisfied,full)",
                "onAfterTransition(eat,satisfied,full)",
                "onAfterEat(eat,satisfied,full)",
            ),
            fired,
        )

        fired.clear()
        assertTrue(machine.fire("rest"))
        assertEquals("hungry", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(rest,full,hungry)",
                "onBeforeRest(rest,full,hungry)",
                "onLeaveState(rest,full,hungry)",
                "onLeaveFull(rest,full,hungry)",
                "onTransition(rest,full,hungry)",
                "onEnterState(rest,full,hungry)",
                "onEnterHungry(rest,full,hungry)",
                "onAfterTransition(rest,full,hungry)",
                "onAfterRest(rest,full,hungry)",
            ),
            fired,
        )
    }

    @Test
    fun lifecycleEventsForCustomInitTransition() {
        // Parity with ts/test/lifecycle.test.ts 'lifecycle events for custom
        // init transition': the init object form registers the boot
        // transition from 'booting' to 'complete' and runs its lifecycle
        // during construction.
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeBoot", "onLeaveState",
            "onLeaveBooting", "onLeaveComplete", "onTransition",
            "onEnterState", "onEnterBooting", "onEnterComplete",
            "onAfterTransition", "onAfterBoot",
        )
        val fired = mutableListOf<String>()
        val machine = Machine(
            spec(
                init = mapOf("name" to "boot", "from" to "booting", "to" to "complete"),
                transitions = emptyList(),
            ),
            hooks = hookIds.associateWith { id ->
                { ctx: LifecycleContext -> fired.add("$id(${ctx.transition},${ctx.from},${ctx.to})") }
            },
        )

        assertEquals("complete", machine.state)
        assertEquals(listOf("booting", "complete"), machine.allStates())
        assertEquals(listOf("boot"), machine.allTransitions())
        assertEquals(emptyList(), machine.transitions())

        assertEquals(
            listOf(
                "onBeforeTransition(boot,booting,complete)",
                "onBeforeBoot(boot,booting,complete)",
                "onLeaveState(boot,booting,complete)",
                "onLeaveBooting(boot,booting,complete)",
                "onTransition(boot,booting,complete)",
                "onEnterState(boot,booting,complete)",
                "onEnterComplete(boot,booting,complete)",
                "onAfterTransition(boot,booting,complete)",
                "onAfterBoot(boot,booting,complete)",
            ),
            fired,
        )
    }

    // ------------------------------------------------------------------
    // introspection (ts/test/introspection.test.ts)
    // ------------------------------------------------------------------

    @Test
    fun `is`() {
        val machine = trafficLight()

        assertEquals("green", machine.state)
        assertTrue(machine.`is`("green"))
        assertFalse(machine.`is`("yellow"))

        machine.fire("warn")

        assertEquals("yellow", machine.state)
        assertFalse(machine.`is`("green"))
        assertTrue(machine.`is`("yellow"))
    }

    @Test
    fun canAndCannot() {
        val machine = Machine(
            spec(
                init = "green",
                transitions = listOf(
                    t("warn", "green", "yellow"),
                    t("panic", "yellow", "red"),
                    t("calm", "red", "yellow"),
                ),
            )
        )

        assertEquals("green", machine.state)
        assertTrue(machine.can("warn"))
        assertFalse(machine.can("panic"))
        assertFalse(machine.can("calm"))
        assertFalse(machine.cannot("warn"))
        assertTrue(machine.cannot("panic"))
        assertTrue(machine.cannot("calm"))

        machine.fire("warn")
        assertEquals("yellow", machine.state)
        assertFalse(machine.can("warn"))
        assertTrue(machine.can("panic"))
        assertFalse(machine.can("calm"))
        assertTrue(machine.cannot("warn"))
        assertFalse(machine.cannot("panic"))
        assertTrue(machine.cannot("calm"))

        machine.fire("panic")
        assertEquals("red", machine.state)
        assertFalse(machine.can("warn"))
        assertFalse(machine.can("panic"))
        assertTrue(machine.can("calm"))
        assertTrue(machine.cannot("warn"))
        assertTrue(machine.cannot("panic"))
        assertFalse(machine.cannot("calm"))

        // unknown events never crash
        assertFalse(machine.can("jibber"))
        assertTrue(machine.cannot("jabber"))
    }

    @Test
    fun allStates() {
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

        // the TS core includes the 'none' pseudo-state; Kotlin starts from
        // the declared states only (documented parity decision)
        assertEquals(listOf("done", "green", "red", "yellow"), machine.allStates())
    }

    @Test
    fun allTransitions() {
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

        // sorted, every declared event (the TS core's implicit 'init' entry
        // is not part of the Kotlin contract surface)
        assertEquals(
            listOf("calm", "clear", "finish", "panic", "warn"),
            machine.allTransitions(),
        )
    }

    @Test
    fun validTransitions() {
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

        assertEquals("green", machine.state)
        assertEquals(listOf("finish", "warn"), machine.transitions())

        machine.fire("warn")
        assertEquals("yellow", machine.state)
        assertEquals(listOf("clear", "panic"), machine.transitions())

        machine.fire("panic")
        assertEquals("red", machine.state)
        assertEquals(listOf("calm"), machine.transitions())

        machine.fire("calm")
        assertEquals("yellow", machine.state)
        assertEquals(listOf("clear", "panic"), machine.transitions())

        machine.fire("clear")
        assertEquals("green", machine.state)
        assertEquals(listOf("finish", "warn"), machine.transitions())

        machine.fire("finish")
        assertEquals("done", machine.state)
        assertEquals(emptyList(), machine.transitions())
    }

    // ------------------------------------------------------------------
    // errors (ts/test/errors.test.ts, except the apply/pending parts)
    // ------------------------------------------------------------------

    @Test
    fun invalidTransitionRaisesAndLeavesStateUnchanged() {
        val machine = Machine(
            spec(
                init = "none",
                transitions = listOf(
                    t("step1", "none", "A"),
                    t("step2", "A", "B"),
                ),
            )
        )

        assertEquals("none", machine.state)
        assertTrue(machine.can("step1"))
        assertFalse(machine.can("step2"))

        val error = assertFailsWith<InvalidTransition> { machine.fire("step2") }
        assertEquals("step2", error.event)
        assertEquals("none", error.fromState)
        assertEquals("none", machine.state)
    }

    @Test
    fun exceptionsInHooksAreNotPropagatedAway() {
        // github issue #17 parity: exceptions in lifecycle events are NOT
        // swallowed — fire must propagate them. The hook is attached after
        // construction (parity with the TS suite, where the logger method
        // exists but the init transition does not list it).
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step", "none", "complete"))),
        )
        machine.observe("onTransition") { throw RuntimeException("oops") }

        assertEquals("none", machine.state)

        val error = assertFailsWith<RuntimeException> { machine.fire("step") }
        assertEquals("oops", error.message)
    }

    // ------------------------------------------------------------------
    // data (ts/test/construction.test.ts: custom data; contract fixtures)
    // ------------------------------------------------------------------

    @Test
    fun dataIsMixedIntoTheMachine() {
        val machine = Machine(
            spec(
                init = "A",
                transitions = listOf(
                    t("step1", "A", "B"),
                    t("step2", "B", "C"),
                ),
                data = mapOf("value" to 42),
            )
        )

        assertEquals("A", machine.state)
        assertEquals(42, machine.data["value"])

        machine.fire("step1")

        assertEquals("B", machine.state)
        assertEquals(42, machine.data["value"])
    }

    // ------------------------------------------------------------------
    // camelization (ts/test/transitions.test.ts + lifecycle.test.ts)
    // ------------------------------------------------------------------

    @Test
    fun eventNamesWithDashOrUnderscoreCamelizeHookIds() {
        // Parity with the TS core's camelize: hook ids are generated from
        // camelized targets — 'do-with-dash' -> onBeforeDoWithDash etc.
        val hookIds = listOf(
            "onBeforeTransition", "onBeforeDoWithDash", "onBeforeDoWithUnderscore",
            "onBeforeDoAlreadyCamelized", "onLeaveState", "onLeaveHasDash",
            "onLeaveHasUnderscore", "onLeaveAlreadyCamelized", "onTransition",
            "onEnterState", "onEnterHasDash", "onEnterHasUnderscore",
            "onEnterAlreadyCamelized", "onAfterTransition", "onAfterDoWithDash",
            "onAfterDoWithUnderscore", "onAfterDoAlreadyCamelized",
        )
        val (machine, fired) = observed(
            spec(
                init = "has-dash",
                transitions = listOf(
                    t("do-with-dash", "has-dash", "has_underscore"),
                    t("do_with_underscore", "has_underscore", "alreadyCamelized"),
                    t("doAlreadyCamelized", "alreadyCamelized", "has-dash"),
                ),
            ),
            hookIds,
        )

        assertEquals("has-dash", machine.state)

        fired.clear()
        assertTrue(machine.fire("do-with-dash"))
        assertEquals("has_underscore", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(do-with-dash,has-dash,has_underscore)",
                "onBeforeDoWithDash(do-with-dash,has-dash,has_underscore)",
                "onLeaveState(do-with-dash,has-dash,has_underscore)",
                "onLeaveHasDash(do-with-dash,has-dash,has_underscore)",
                "onTransition(do-with-dash,has-dash,has_underscore)",
                "onEnterState(do-with-dash,has-dash,has_underscore)",
                "onEnterHasUnderscore(do-with-dash,has-dash,has_underscore)",
                "onAfterTransition(do-with-dash,has-dash,has_underscore)",
                "onAfterDoWithDash(do-with-dash,has-dash,has_underscore)",
            ),
            fired,
        )

        fired.clear()
        assertTrue(machine.fire("do_with_underscore"))
        assertEquals("alreadyCamelized", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(do_with_underscore,has_underscore,alreadyCamelized)",
                "onBeforeDoWithUnderscore(do_with_underscore,has_underscore,alreadyCamelized)",
                "onLeaveState(do_with_underscore,has_underscore,alreadyCamelized)",
                "onLeaveHasUnderscore(do_with_underscore,has_underscore,alreadyCamelized)",
                "onTransition(do_with_underscore,has_underscore,alreadyCamelized)",
                "onEnterState(do_with_underscore,has_underscore,alreadyCamelized)",
                "onEnterAlreadyCamelized(do_with_underscore,has_underscore,alreadyCamelized)",
                "onAfterTransition(do_with_underscore,has_underscore,alreadyCamelized)",
                "onAfterDoWithUnderscore(do_with_underscore,has_underscore,alreadyCamelized)",
            ),
            fired,
        )

        fired.clear()
        assertTrue(machine.fire("doAlreadyCamelized"))
        assertEquals("has-dash", machine.state)
        assertEquals(
            listOf(
                "onBeforeTransition(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onBeforeDoAlreadyCamelized(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onLeaveState(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onLeaveAlreadyCamelized(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onTransition(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onEnterState(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onEnterHasDash(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onAfterTransition(doAlreadyCamelized,alreadyCamelized,has-dash)",
                "onAfterDoAlreadyCamelized(doAlreadyCamelized,alreadyCamelized,has-dash)",
            ),
            fired,
        )
    }

    // ------------------------------------------------------------------
    // issues (ts/test/issues.test.ts: #12 sync part, #17, #64)
    // ------------------------------------------------------------------

    @Test
    fun issue12TransitionReturnValues() {
        // github issue #12 parity (synchronous part): a successful
        // transition returns true; a halted one returns false. The async
        // promise form is TypeScript-only and skipped (SUITE.md tier 3).
        val machine = Machine(
            spec(
                init = "none",
                transitions = listOf(
                    t("init", "none", "A"),
                    t("cancelled", "A", "X"),
                ),
            ),
            hooks = mapOf("onBeforeCancelled" to { false }),
        )

        assertTrue(machine.fire("init"), "successful transition returns true")
        assertEquals("A", machine.state)

        assertFalse(machine.fire("cancelled"), "cancelled transition returns false")
        assertEquals("A", machine.state)
    }

    @Test
    fun issue64DoubleWildcardDoesNotChangeState() {
        // github issue #64 parity: a transition with a wildcard from and no
        // destination does not change the state, no matter how many times
        // it is fired.
        val machine = Machine(
            spec(init = "none", transitions = listOf(t("step", "*")))
        )

        assertEquals("none", machine.state)

        assertTrue(machine.fire("step"))
        assertEquals("none", machine.state)
        assertTrue(machine.fire("step"))
        assertEquals("none", machine.state)
    }
}