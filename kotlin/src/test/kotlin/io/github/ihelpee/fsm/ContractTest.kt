package io.github.ihelpee.fsm

import com.fasterxml.jackson.core.type.TypeReference
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ContractTest {
    private val mapper = jacksonObjectMapper()
    private val examplesDir = File("..", "spec/examples")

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

    private fun build(fixture: Map<String, Any?>): Machine {
        @Suppress("UNCHECKED_CAST")
        val spec = fixture["spec"] as Map<String, Any?>
        return Machine(spec)
    }

    private fun setup(machine: Machine, events: List<String>) {
        for (event in events) {
            assertTrue(machine.fire(event), "setup event $event failed")
        }
    }

    @Test
    fun initialState() {
        for ((name, fixture) in loadFixtures()) {
            @Suppress("UNCHECKED_CAST")
            val expect = fixture["expect"] as Map<String, Any?>
            assertEquals(expect["initialState"], build(fixture).state, "$name: initial state")
        }
    }

    @Test
    fun cases() {
        for ((name, fixture) in loadFixtures()) {
            @Suppress("UNCHECKED_CAST")
            val cases = (fixture["expect"] as Map<String, Any?>)["cases"] as List<Map<String, Any?>>
            cases.forEachIndexed { i, case ->
                @Suppress("UNCHECKED_CAST")
                val setupEvents = case["setup"] as List<String>
                val event = case["event"] as String
                val machine = build(fixture)
                setup(machine, setupEvents)
                assertTrue(machine.can(event), "$name case $i: can($event) is false")
                assertTrue(machine.fire(event))
                assertEquals(case["to"], machine.state, "$name case $i: state")
            }
        }
    }

    @Test
    fun invalid() {
        for ((name, fixture) in loadFixtures()) {
            @Suppress("UNCHECKED_CAST")
            val invalids = (fixture["expect"] as Map<String, Any?>)["invalid"] as List<Map<String, Any?>>
            invalids.forEachIndexed { i, case ->
                @Suppress("UNCHECKED_CAST")
                val setupEvents = case["setup"] as List<String>
                val event = case["event"] as String
                val machine = build(fixture)
                setup(machine, setupEvents)
                assertFailsWith<InvalidTransition> { machine.fire(event) }
                assertEquals(case["state"], machine.state, "$name invalid $i: state unchanged")
                if (event == "nonexistent") {
                    assertFalse(machine.can(event))
                }
            }
        }
    }

    @Test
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

    @Test
    fun invalidSpec() {
        assertFailsWith<IllegalArgumentException> {
            Machine(mapOf("init" to "", "transitions" to emptyList<Map<String, Any?>>()))
        }
    }
}