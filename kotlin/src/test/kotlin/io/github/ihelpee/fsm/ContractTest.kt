package io.github.ihelpee.fsm

import com.fasterxml.jackson.core.type.TypeReference
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import kotlin.test.Test as JTest

/**
 * The exception a throwing lifecycle hook raises in the contract runner's
 * `exceptions` block (issue #17). A dedicated type keeps
 * [kotlin.test.assertFailsWith] precise: it only matches the hook's throw,
 * never an unrelated engine failure.
 */
private class HookBoom : RuntimeException("boom")

/**
 * Contract runner v2: every fixture in spec/examples/ must pass the same
 * behaviour for every implementation. Contract v2 is documented in
 * contracts/README.md.
 *
 * Mirrors ts/test/contract.test.ts: each fixture runs on a fresh machine
 * per case; the lifecycle runner registers a logging observer for every
 * hook id the fixture mentions and asserts the fired sequence.
 */
class ContractTest {
    private val mapper = jacksonObjectMapper()
    private val examplesDir = File("..", "spec/examples")

    /** camelizes a target: event `open` -> `Open`, state `closed` -> `Closed`. */
    private fun cap(target: String): String = target.replaceFirstChar { it.uppercase() }

    private fun loadFixtures(): List<Pair<String, Map<String, Any?>>> {
        val files = examplesDir.listFiles { f -> f.extension == "json" }?.sorted()
            ?: error("examples dir not found: ${examplesDir.absolutePath}")
        return files.map { file ->
            file.nameWithoutExtension to mapper.readValue(
                file.readText(),
                object : TypeReference<Map<String, Any?>>() {}
            )
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun expect(fixture: Map<String, Any?>): Map<String, Any?> =
        fixture["expect"] as Map<String, Any?>

    @Suppress("UNCHECKED_CAST")
    private fun spec(fixture: Map<String, Any?>): Map<String, Any?> =
        fixture["spec"] as Map<String, Any?>

    private fun build(fixture: Map<String, Any?>): Machine = Machine(spec(fixture))

    private fun setup(machine: Machine, events: List<String>) {
        for (event in events) {
            assertTrue(machine.fire(event), "setup event $event failed")
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun stringList(map: Map<String, Any?>, key: String): List<String> =
        map[key] as List<String>? ?: emptyList()

    /**
     * Every hook id the fixture's callbacks JSON registers (same translation
     * as the TS runner's callbacksToMethods hookIds).
     */
    private fun callbacksHookIds(fixture: Map<String, Any?>): Set<String> {
        val ids = mutableSetOf<String>()
        @Suppress("UNCHECKED_CAST")
        val callbacks = spec(fixture)["callbacks"] as? Map<String, Map<String, Any?>>
            ?: return ids
        for ((family, targets) in callbacks) {
            val events = targets.values
                .flatMap { value -> when (value) {
                    is String -> listOf(value)
                    is List<*> -> value.map { it as String }
                    else -> emptyList()
                } }
                .toSet()
            when (family) {
                "onBeforeTransition" -> ids.add("onBeforeTransition")
                "onBefore" -> events.forEach { ids.add("onBefore${cap(it)}") }
                "onLeaveState" -> ids.add("onLeaveState")
                "onLeave" -> targets.keys.filter { it != "*" }.forEach { ids.add("onLeave${cap(it)}") }
                "onTransition" -> ids.add("onTransition")
                "onEnterState" -> ids.add("onEnterState")
                "onEnter" -> targets.keys.filter { it != "*" }.forEach { ids.add("onEnter${cap(it)}") }
                "onState" -> targets.keys.filter { it != "*" }.forEach { ids.add("on${cap(it)}") }
                "onAfterTransition" -> ids.add("onAfterTransition")
                "onAfter" -> events.forEach { ids.add("onAfter${cap(it)}") }
                "on" -> events.forEach { ids.add("on${cap(it)}") }
            }
        }
        return ids
    }

    /** Collects every hook id a fixture's lifecycle/halted entries mention. */
    private fun allHookIds(fixture: Map<String, Any?>): Set<String> {
        val ids = mutableSetOf<String>()
        ids.addAll(callbacksHookIds(fixture))
        @Suppress("UNCHECKED_CAST")
        val lifecycle = expect(fixture)["lifecycle"] as? List<Map<String, Any?>> ?: emptyList()
        @Suppress("UNCHECKED_CAST")
        val halted = expect(fixture)["halted"] as? List<Map<String, Any?>> ?: emptyList()
        lifecycle.forEach { c -> ids.addAll(stringList(c, "order")) }
        halted.forEach { c ->
            ids.add(c["veto"] as String)
            ids.addAll(stringList(c, "notRun"))
        }
        return ids
    }

    /**
     * Builds the machine with a logging observer for every hook id and
     * returns it together with the fired log. Construction fires the
     * implicit `init` transition; the log is reset after construction.
     */
    private fun buildObserved(
        fixture: Map<String, Any?>,
        veto: String?,
    ): Pair<Machine, MutableList<String>> {
        val fired = mutableListOf<String>()
        val machine = build(fixture)
        for (id in allHookIds(fixture)) {
            machine.observe(id) {
                fired.add(id)
                if (id == veto) false else null
            }
        }
        fired.clear()
        return machine to fired
    }

    @JTest
    fun thereAreFixturesToRun() {
        assertTrue(loadFixtures().isNotEmpty(), "no fixtures found in ${examplesDir.absolutePath}")
    }

    @TestFactory
    fun fsmContractV2(): List<DynamicTest> = loadFixtures().flatMap { (name, fixture) ->
        val tests = mutableListOf<DynamicTest>()
        val expect = expect(fixture)

        tests.add(
            org.junit.jupiter.api.DynamicTest.dynamicTest("$name: initial state") {
                assertEquals(expect["initialState"], build(fixture).state, "$name: initial state")
            }
        )

        @Suppress("UNCHECKED_CAST")
        val expectedData = expect["data"] as? Map<String, Any?>
        if (expectedData != null) {
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest("$name: data is readable") {
                    val machine = build(fixture)
                    for ((key, value) in expectedData) {
                        assertEquals(value, machine.data[key], "$name: data[$key]")
                    }
                }
            )
        }

        @Suppress("UNCHECKED_CAST")
        val cases = expect["cases"] as? List<Map<String, Any?>> ?: emptyList()
        cases.forEachIndexed { i, c ->
            val setupEvents = stringList(c, "setup")
            val event = c["event"] as String
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest(
                    "$name: case $i: ${setupEvents.joinToString(" → ")} + $event → ${c["to"]}"
                ) {
                    val machine = build(fixture)
                    setup(machine, setupEvents)
                    assertTrue(machine.can(event), "$name case $i: can($event) is false")
                    assertTrue(machine.fire(event), "$name case $i: fire($event) returned false")
                    assertEquals(c["to"], machine.state, "$name case $i: state")
                }
            )
        }

        @Suppress("UNCHECKED_CAST")
        val invalids = expect["invalid"] as? List<Map<String, Any?>> ?: emptyList()
        invalids.forEachIndexed { i, c ->
            val setupEvents = stringList(c, "setup")
            val event = c["event"] as String
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest(
                    "$name: invalid $i: ${setupEvents.joinToString(" → ")} + $event rejected"
                ) {
                    val machine = build(fixture)
                    setup(machine, setupEvents)
                    assertFalse(machine.can(event), "$name invalid $i: can($event) is true")
                    assertTrue(machine.cannot(event), "$name invalid $i: cannot($event) is false")
                    assertFailsWith<InvalidTransition>(
                        "$name invalid $i: fire($event) did not throw"
                    ) { machine.fire(event) }
                    assertEquals(c["state"], machine.state, "$name invalid $i: state unchanged")
                }
            )
        }

        @Suppress("UNCHECKED_CAST")
        val lifecycle = expect["lifecycle"] as? List<Map<String, Any?>> ?: emptyList()
        @Suppress("UNCHECKED_CAST")
        val halted = expect["halted"] as? List<Map<String, Any?>> ?: emptyList()
        if (lifecycle.isNotEmpty() || halted.isNotEmpty()) {
            lifecycle.forEachIndexed { i, c ->
                val setupEvents = stringList(c, "setup")
                val event = c["event"] as String
                val order = stringList(c, "order")
                tests.add(
                    org.junit.jupiter.api.DynamicTest.dynamicTest(
                        "$name: lifecycle $i: ${setupEvents.joinToString(" → ")} + $event order"
                    ) {
                        val (machine, fired) = buildObserved(fixture, veto = null)
                        setup(machine, setupEvents)
                        fired.clear()
                        assertTrue(machine.fire(event), "$name lifecycle $i: fire returned false")
                        assertEquals(order, fired, "$name lifecycle $i: hook order")
                    }
                )
            }
            halted.forEachIndexed { i, c ->
                val setupEvents = stringList(c, "setup")
                val event = c["event"] as String
                val veto = c["veto"] as String
                val notRun = stringList(c, "notRun")
                tests.add(
                    org.junit.jupiter.api.DynamicTest.dynamicTest(
                        "$name: halted $i: veto at $veto"
                    ) {
                        val (machine, fired) = buildObserved(fixture, veto)
                        setup(machine, setupEvents)
                        fired.clear()
                        assertFalse(machine.fire(event), "$name halted $i: fire returned true")
                        assertEquals(c["state"], machine.state, "$name halted $i: state")
                        for (id in notRun) {
                            assertFalse(fired.contains(id), "$name halted $i: $id must not run")
                        }
                    }
                )
            }
        }

        // Introspection surface (spec/examples/introspection.json): can()
        // is state-scoped and reports false for unknown events (it never
        // throws); is() accepts a string or a list — fixture keys prefixed
        // with `list-` are membership checks over the `-`-separated states
        // that follow (list-idle-active = is(["idle","active"])).
        //
        // Ordering decision: the Kotlin engine returns transitions()/
        // allStates()/allTransitions() SORTED and DEDUPLICATED, while the TS
        // core returns declaration order (and lists the 'none' pseudo-state
        // in allStates / the implicit 'init' in allTransitions). The two
        // lists are therefore compared AS SETS, and the engine's documented
        // exclusions apply: 'none' is not part of allStates() (kotlin/README.
        // md: "the Kotlin port starts from the declared states") and the
        // implicit 'init' event is not part of allTransitions(). What matters
        // is the content, not the presence of the pseudo-state / implicit
        // event, nor the order.
        @Suppress("UNCHECKED_CAST")
        val introspections = expect["introspection"] as? List<Map<String, Any?>> ?: emptyList()
        introspections.forEachIndexed { i, c ->
            val setupEvents = stringList(c, "setup")
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest(
                    "$name: introspection $i: ${setupEvents.joinToString(" → ")}"
                ) {
                    val machine = build(fixture)
                    setup(machine, setupEvents)
                    @Suppress("UNCHECKED_CAST")
                    val canMap = c["can"] as? Map<String, Boolean> ?: emptyMap()
                    for ((event, expected) in canMap) {
                        assertEquals(
                            expected, machine.can(event),
                            "$name introspection $i: can($event)"
                        )
                    }
                    @Suppress("UNCHECKED_CAST")
                    val isMap = c["is"] as? Map<String, Boolean> ?: emptyMap()
                    for ((target, expected) in isMap) {
                        val actual = if (target.startsWith("list-")) {
                            machine.`is`(target.removePrefix("list-").split("-"))
                        } else {
                            machine.`is`(target)
                        }
                        assertEquals(
                            expected, actual,
                            "$name introspection $i: is($target)"
                        )
                    }
                    assertEquals(
                        (c["transitions"] as? List<String>)?.toSet(), machine.transitions().toSet(),
                        "$name introspection $i: transitions() (as set)"
                    )
                    assertEquals(
                        (c["allStates"] as? List<String>)?.filter { it != "none" }?.toSet(),
                        machine.allStates().toSet(),
                        "$name introspection $i: allStates() (as set, 'none' excluded per kotlin/README.md)"
                    )
                    assertEquals(
                        (c["allTransitions"] as? List<String>)?.filter { it != "init" }?.toSet(),
                        machine.allTransitions().toSet(),
                        "$name introspection $i: allTransitions() (as set, implicit 'init' excluded per kotlin/README.md)"
                    )
                }
            )
        }

        // github issue #19: two machines built from the same spec are
        // independent — firing an event on one must not change the state
        // of the other.
        if (expect["independentInstances"] == true) {
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest(
                    "$name: independent instances: firing on one does not change the other"
                ) {
                    val a = build(fixture)
                    val b = build(fixture)
                    val available = a.transitions()
                    assertTrue(available.isNotEmpty(), "$name: no transitions available")
                    assertTrue(a.fire(available.first()), "$name: fire(${available.first()}) returned false")
                    assertEquals(expect["initialState"], b.state, "$name: instance b state changed")
                    // `available` was captured BEFORE the fire, so it is the
                    // transitions list b must still report (a itself moved to
                    // a new state, so a.transitions() now differs).
                    assertEquals(available.toSet(), b.transitions().toSet(), "$name: instance b transitions changed")
                }
            )
        }

        // github issue #17: exceptions raised inside lifecycle hooks
        // propagate to the caller (they are not swallowed). A throw before
        // the state-change step (6) leaves the state unchanged; after it,
        // the state has already changed. Same block as
        // python/tests/test_contract.py; the throwing-hook pattern follows
        // SuiteTest.exceptionsInHooksAreNotPropagatedAway (the hook is
        // attached with observe() after construction, so observers
        // accumulate and the pending flag is cleared on the way out).
        @Suppress("UNCHECKED_CAST")
        val exceptions = expect["exceptions"] as? List<Map<String, Any?>> ?: emptyList()
        exceptions.forEachIndexed { i, c ->
            val setupEvents = stringList(c, "setup")
            val event = c["event"] as String
            val hook = c["hook"] as String
            tests.add(
                org.junit.jupiter.api.DynamicTest.dynamicTest(
                    "$name: exception $i: $hook throws on $event"
                ) {
                    val machine = build(fixture)
                    machine.observe(hook) { throw HookBoom() }
                    setup(machine, setupEvents)
                    assertFailsWith<HookBoom>(
                        "$name exception $i: fire($event) did not propagate the hook exception"
                    ) { machine.fire(event) }
                    assertEquals(c["state"], machine.state, "$name exception $i: state")
                }
            )
        }

        tests
    }

    @JTest
    fun transitionsSorted() {
        val machine = Machine(
            mapOf(
                "init" to "a",
                "transitions" to listOf(
                    mapOf("name" to "zeta", "from" to "a", "to" to "b"),
                    mapOf("name" to "alpha", "from" to "a", "to" to "c"),
                    mapOf("name" to "mid", "from" to "*", "to" to "a"),
                ),
            )
        )
        assertEquals(listOf("alpha", "mid", "zeta"), machine.transitions())
    }

    @JTest
    fun invalidSpec() {
        assertFailsWith<IllegalArgumentException> {
            Machine(mapOf("init" to "", "transitions" to emptyList<Map<String, Any?>>()))
        }
    }

    @JTest
    fun isAndDataAccessors() {
        val machine = Machine(
            mapOf(
                "init" to "a",
                "data" to mapOf("x" to 1),
                "transitions" to listOf(mapOf("name" to "go", "from" to "a", "to" to "b")),
            )
        )
        assertTrue(machine.`is`("a"))
        assertFalse(machine.`is`("b"))
        assertEquals(1, machine.data["x"])
        assertTrue(machine.fire("go"))
        assertTrue(machine.`is`("b"))
        assertTrue(machine.allStates().containsAll(listOf("a", "b")))
        assertEquals(listOf("go"), machine.allTransitions())
    }
}