package io.github.ihelpee.fsm

/**
 * Raised when firing an event unavailable in the current state.
 */
class InvalidTransition(
    val event: String,
    val fromState: String,
) : RuntimeException("transition is invalid in current state: $event from $fromState")

/**
 * A finite state machine built from a specification map.
 *
 * Reads the language-neutral specification (spec/) and passes the contract
 * tests (contracts/). Contract v1 is documented in contracts/README.md.
 */
class Machine(spec: Map<String, Any?>) {
    var state: String = (spec["init"] as? String ?: "")
        private set

    private val states = mutableSetOf<String>()
    private val map = mutableMapOf<String, MutableMap<String, String>>()
    private val wildcard = mutableMapOf<String, String>()

    init {
        val init = spec["init"] as? String
        require(!init.isNullOrEmpty()) { "fsm: init state is required" }
        state = init
        states.add(init)

        @Suppress("UNCHECKED_CAST")
        val transitions = spec["transitions"] as? List<Map<String, Any?>> ?: emptyList()
        for (transition in transitions) {
            val name = transition["name"] as? String ?: ""
            val to = transition["to"] as? String
            require(!to.isNullOrEmpty()) { "fsm: transition $name: to state is required" }

            val fromSpec = transition["from"] ?: WILDCARD
            val froms: List<String> = when (fromSpec) {
                is String -> listOf(fromSpec)
                is List<*> -> fromSpec.map { it as String }
                else -> error("fsm: transition $name: from must be a string or a list")
            }
            require(froms.isNotEmpty()) { "fsm: transition $name: from list is empty" }

            for (from in froms) {
                addState(from)
                if (from == WILDCARD) {
                    wildcard[name] = to
                } else {
                    map.getOrPut(from) { mutableMapOf() }[name] = to
                }
            }
        }
    }

    fun can(event: String): Boolean =
        map[state]?.containsKey(event) == true || wildcard.containsKey(event)

    fun cannot(event: String): Boolean = !can(event)

    /** Runs the event. Throws InvalidTransition when unavailable. */
    fun fire(event: String): Boolean {
        val to = map[state]?.get(event) ?: wildcard[event]
            ?: throw InvalidTransition(event, state)
        addState(to)
        state = to
        return true
    }

    /** Events available from the current state, sorted. */
    fun transitions(): List<String> =
        ((map[state]?.keys ?: emptySet()) + wildcard.keys).sorted()

    /** Every state known to the machine, sorted. */
    fun allStates(): List<String> = states.sorted()

    /** Every event declared, sorted. */
    fun allTransitions(): List<String> =
        (map.values.flatMap { it.keys } + wildcard.keys).distinct().sorted()

    private fun addState(name: String) {
        states.add(name)
    }

    private companion object {
        const val WILDCARD = "*"
    }
}