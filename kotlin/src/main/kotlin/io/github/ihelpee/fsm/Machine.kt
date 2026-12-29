package io.github.ihelpee.fsm

/**
 * Raised when firing an event unavailable in the current state.
 */
class InvalidTransition(
    val event: String,
    val fromState: String,
) : RuntimeException("transition is invalid in current state: $event from $fromState")

/**
 * A custom init transition: `{ "init": { "name": "boot", "from": "booting", "to": "complete" } }`.
 * `from` defaults to the pseudo-state (TS core's `'none'`) and `to` to the
 * destination the machine ends up in. Construction runs the lifecycle for
 * `name` from `from` to `to` and the machine starts at `to`.
 */
class InitTransition(val name: String, val from: String?, val to: String?)

/**
 * Context passed to every lifecycle hook: the event being fired, the state
 * it was fired from, the destination state and the transition name
 * (`transition` == `event`, parity with the TypeScript core).
 */
class LifecycleContext(
    val event: String,
    val from: String,
    val to: String,
    val transition: String,
)

/**
 * A finite state machine built from a specification map.
 *
 * Reads the language-neutral specification (spec/) and passes the contract
 * tests (contracts/). Contract v2 is documented in contracts/README.md:
 * core (state/is/can/cannot/fire/transitions/allStates/allTransitions/data)
 * plus the full lifecycle (callbacks with the fixed hook queue), halt
 * (a hook returning false stops the transition and fire returns false) and
 * the implicit `init` transition fired at construction.
 */
class Machine(spec: Map<String, Any?>, hooks: Map<String, (LifecycleContext) -> Any?> = emptyMap()) {
    /** The current state (starts at `spec.init`). */
    var state: String = ""
        private set

    /** The key/value pairs of `spec.data`, readable from the machine. */
    val data: Map<String, Any?>

    private val observers = mutableMapOf<String, (LifecycleContext) -> Any?>()
    private val states = mutableSetOf<String>()
    private val map = mutableMapOf<String, MutableMap<String, String>>()
    private val wildcard = mutableMapOf<String, String>()
    private val callbacks = mutableMapOf<String, Map<String, List<String>>>()

    init {
        // Hooks attached before construction (e.g. for custom init
        // transition hooks, which run during construction) go through the
        // constructor parameter; dynamic observers attach later via observe.
        observers.putAll(hooks)

        val initSpec = parseInit(spec["init"])

        @Suppress("UNCHECKED_CAST")
        val transitions = spec["transitions"] as? List<Map<String, Any?>> ?: emptyList()
        for (transition in transitions) {
            val name = transition["name"] as? String ?: ""
            val to = transition["to"] as? String ?: WILDCARD

            val fromSpec = transition["from"] ?: WILDCARD
            val froms: List<String> = when (fromSpec) {
                is String -> listOf(fromSpec)
                is List<*> -> fromSpec.map { it as String }
                else -> error("fsm: transition $name: from must be a string or a list")
            }
            require(froms.isNotEmpty()) { "fsm: transition $name: from list is empty" }

            for (from in froms) {
                if (from == WILDCARD) {
                    wildcard[name] = to
                } else {
                    addState(from)
                    map.getOrPut(from) { mutableMapOf() }[name] = to
                }
                // declared destinations become known states at construction
                // (parity with the TS core's mapTransition/addState)
                if (to != WILDCARD) addState(to)
            }
        }

        @Suppress("UNCHECKED_CAST")
        val rawCallbacks = spec["callbacks"] as? Map<String, Any?> ?: emptyMap()
        for ((family, rawTargets) in rawCallbacks) {
            @Suppress("UNCHECKED_CAST")
            val targets = rawTargets as? Map<String, Any?> ?: emptyMap()
            callbacks[family] = targets.mapValues { (_, value) ->
                when (value) {
                    is String -> listOf(value)
                    is List<*> -> value.map { it as String }
                    null -> emptyList()
                    else -> error("fsm: callbacks $family: target list must be a string or a list")
                }
            }
        }

        @Suppress("UNCHECKED_CAST")
        data = (spec["data"] as? Map<String, Any?>) ?: emptyMap()

        when (initSpec) {
            is String -> {
                state = initSpec
                addState(initSpec)
                // Construction fires the implicit `init` transition (from a
                // pseudo-state to `spec.init`); hooks only run if they list `init`.
                runLifecycle(INIT_EVENT, PSEUDO_STATE, initSpec)
            }
            is InitTransition -> {
                val name = initSpec.name
                val to = initSpec.to ?: ""
                if (initSpec.from != null) addState(initSpec.from)
                map.getOrPut(initSpec.from ?: PSEUDO_STATE) { mutableMapOf() }[name] = to
                // The custom init transition runs the full lifecycle
                // (contracts/SUITE.md: custom init transition hooks).
                runLifecycle(name, initSpec.from ?: PSEUDO_STATE, to)
                state = to
                addState(to)
            }
            else -> error("fsm: unreachable init shape")
        }
    }

    private fun parseInit(raw: Any?): Any {
        return when (raw) {
            is String -> {
                require(raw.isNotEmpty()) { "fsm: init state is required" }
                raw
            }
            is Map<*, *> -> {
                val name = raw["name"] as? String
                require(!name.isNullOrEmpty()) { "fsm: custom init requires a name" }
                val from = raw["from"] as? String
                val to = raw["to"] as? String
                require(!(from.isNullOrEmpty() && to.isNullOrEmpty())) {
                    "fsm: custom init requires from or to"
                }
                InitTransition(name, from, to)
            }
            else -> error("fsm: init must be a state name or a transition object")
        }
    }

    /** True when the current state equals `target`. */
    fun `is`(target: String): Boolean = state == target

    /** True when the current state is a member of [targets] (parity with the
     * TypeScript core's `is([...])` array membership). */
    fun `is`(targets: List<String>): Boolean = targets.any { it == state }

    /** True when `event` is available from the current state. */
    fun can(event: String): Boolean =
        map[state]?.containsKey(event) == true || wildcard.containsKey(event)

    /** The negation of [can]. */
    fun cannot(event: String): Boolean = !can(event)

    /**
     * Attaches a dynamic hook under [hookId] (parity with the TypeScript
     * core's `observe`). When a queued hook has an observer, the observer
     * runs instead of the default no-op; returning the boolean `false`
     * halts the transition.
     */
    fun observe(hookId: String, hook: (LifecycleContext) -> Any?) {
        observers[hookId] = hook
    }

    /**
     * Runs the event. Throws [InvalidTransition] when unavailable (state
     * unchanged); runs the lifecycle and returns `true`, or returns `false`
     * when a hook halts the transition.
     */
    fun fire(event: String): Boolean {
        val resolved = map[state]?.get(event) ?: wildcard[event]
            ?: throw InvalidTransition(event, state)
        // A wildcard destination (or a missing `to`) is a no-op: the machine
        // stays in its current state (parity with the TypeScript core).
        val to = if (resolved == WILDCARD) state else resolved
        addState(to)
        return runLifecycle(event, state, to)
    }

    /** Events available from the current state, sorted. */
    fun transitions(): List<String> =
        ((map[state]?.keys ?: emptySet()) + wildcard.keys).sorted()

    /** Every state known to the machine, sorted. */
    fun allStates(): List<String> = states.sorted()

    /** Every event declared, sorted. */
    fun allTransitions(): List<String> =
        (map.values.flatMap { it.keys } + wildcard.keys).distinct().sorted()

    /**
     * Runs the fixed lifecycle queue (contracts/README.md) from [from] to
     * [to]. A hook returning the boolean `false` stops the queue and this
     * returns `false`; halts before the state-change step leave the state
     * unchanged, halts after it leave the state already changed.
     */
    private fun runLifecycle(event: String, from: String, to: String): Boolean {
        val changed = from != to
        val context = LifecycleContext(event, from, to, event)

        fun runHook(hookId: String): Boolean {
            val hook = observers[hookId] ?: return true
            return hook(context) != false
        }

        // A hook runs when its family's callbacks register the event OR a
        // dynamic observer is attached (parity with the TS core, where the
        // runner registers methods for every hook id).
        fun active(family: String, hookId: String, matches: () -> Boolean): Boolean =
            observers.containsKey(hookId) || matches()

        // 1 — onBeforeTransition (always)
        if (active("onBeforeTransition", "onBeforeTransition") { fires("onBeforeTransition", event) }
            && !runHook("onBeforeTransition")) return false
        // 2 — onBefore<Event> (always)
        if (active("onBefore", "onBefore" + cap(event)) { fires("onBefore", event) }
            && !runHook("onBefore" + cap(event))) return false
        // 3 — onLeaveState (from != to)
        if (changed && active("onLeaveState", "onLeaveState") { fires("onLeaveState", event) }
            && !runHook("onLeaveState")) return false
        // 4 — onLeave<State> (from != to, state = from)
        if (changed && active("onLeave", "onLeave" + cap(from)) { firesForState("onLeave", from, event) }
            && !runHook("onLeave" + cap(from))) return false
        // 5 — onTransition (always)
        if (active("onTransition", "onTransition") { fires("onTransition", event) }
            && !runHook("onTransition")) return false
        // 6 — the state change
        state = to
        // 7 — onEnterState (from != to)
        if (changed && active("onEnterState", "onEnterState") { fires("onEnterState", event) }
            && !runHook("onEnterState")) return false
        // 8 — onEnter<State> (from != to, state = to)
        if (changed && active("onEnter", "onEnter" + cap(to)) { firesForState("onEnter", to, event) }
            && !runHook("onEnter" + cap(to))) return false
        // 9 — on<State> (from != to, state = to)
        if (changed && active("onState", "on" + cap(to)) { firesForState("onState", to, event) }
            && !runHook("on" + cap(to))) return false
        // 10 — onAfterTransition (always)
        if (active("onAfterTransition", "onAfterTransition") { fires("onAfterTransition", event) }
            && !runHook("onAfterTransition")) return false
        // 11 — onAfter<Event> (always)
        if (active("onAfter", "onAfter" + cap(event)) { fires("onAfter", event) }
            && !runHook("onAfter" + cap(event))) return false
        // 12 — on<Event> (always)
        if (active("on", "on" + cap(event)) { fires("on", event) }
            && !runHook("on" + cap(event))) return false
        return true
    }

    /**
     * True when the family's target map lists [event]: the `"*"` key matches
     * any event, an explicit event key matches that event, and an explicit
     * event in any target list matches too.
     */
    private fun fires(family: String, event: String): Boolean {
        val targets = callbacks[family] ?: return false
        return targets.keys.any { it == WILDCARD || it == event } ||
            targets.values.any { event in it }
    }

    /** True when the state-targeted family lists [event] under [state]. */
    private fun firesForState(family: String, state: String, event: String): Boolean {
        val targets = callbacks[family] ?: return false
        return event in (targets[state] ?: return false)
    }

    private fun addState(name: String) {
        states.add(name)
    }

    private companion object {
        const val WILDCARD = "*"
        const val INIT_EVENT = "init"
        // the pseudo-state the implicit init transition fires from (the TS
        // core calls it 'none'; parity with ts/src/app/app.ts defaults)
        const val PSEUDO_STATE = "none"

        /**
         * Camelizes a target for hook ids (parity with the TypeScript core's
         * camelize): splits on `_` and `-`; a single word whose first
         * character is already lowercase is returned untouched. Otherwise the
         * first word is lowercased and every later word has its first
         * character uppercased and the rest lowercased —
         * `has_UPPER` -> `hasUpper`, `WORD_with_CASE` -> `wordWithCase`,
         * `do-with-dash` -> `doWithDash`; then the first letter is
         * capitalized: `hasUpper` -> `HasUpper`, `closed` -> `Closed`.
         */
        fun cap(target: String): String {
            if (target.isEmpty()) return target
            val words = target.split('_', '-')
            val camelized = if (words.size == 1 && words[0].first().isLowerCase()) {
                target
            } else {
                words[0].lowercase() + words.drop(1).joinToString("") { word ->
                    if (word.isEmpty()) {
                        ""
                    } else {
                        word.substring(0, 1).uppercase() + word.substring(1).lowercase()
                    }
                }
            }
            return camelized.replaceFirstChar { it.uppercase() }
        }
    }
}
