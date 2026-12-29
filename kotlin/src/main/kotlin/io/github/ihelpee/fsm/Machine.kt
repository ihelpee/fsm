package io.github.ihelpee.fsm

/**
 * Raised when firing an event unavailable in the current state.
 */
class InvalidTransition(
    val event: String,
    val fromState: String,
) : RuntimeException("transition is invalid in current state: $event from $fromState")

/**
 * Raised when firing an event while another transition is still in progress
 * (reentrant fire from inside a lifecycle hook). Parity with the TypeScript
 * core's `onPendingTransition` (jsm.ts): "transition is invalid while
 * previous transition is still in progress". Follows the engine's idiom of a
 * dedicated exception per fire-time failure (see [InvalidTransition]).
 */
class PendingTransition(
    val event: String,
    val fromState: String,
) : RuntimeException("transition is invalid while previous transition is still in progress")

/**
 * A custom init transition: `{ "init": { "name": "boot", "from": "booting", "to": "complete" } }`.
 * `from` defaults to the pseudo-state (TS core's `'none'`) and `to` to the
 * destination the machine ends up in. Construction runs the lifecycle for
 * `name` from `from` to `to` — the machine sits at `from` until the
 * lifecycle's state-change step moves it to `to`, so a veto before that
 * step leaves the machine at `from` (parity with the TS core).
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

    // Parity with the TS core (jsm.ts `observe`): observers ACCUMULATE per
    // hook id and all run, in attach order (a `false` from one halts before
    // the later ones run). A plain map assignment would replace.
    private val observers = mutableMapOf<String, MutableList<(LifecycleContext) -> Any?>>()
    private val states = mutableSetOf<String>()
    private val map = mutableMapOf<String, MutableMap<String, String>>()
    private val wildcard = mutableMapOf<String, String>()
    private val callbacks = mutableMapOf<String, Map<String, List<String>>>()

    /**
     * True while a transition (including the implicit init transition at
     * construction) is running its lifecycle queue. Parity with the TS
     * core's `pending` flag (jsm.ts `beginTransit`/`endTransit`/`failTransit`):
     * `can()` answers false while pending and a reentrant `fire()` throws.
     */
    private var pending = false

    init {
        // Hooks attached before construction (e.g. for custom init
        // transition hooks, which run during construction) go through the
        // constructor parameter; dynamic observers attach later via observe.
        hooks.forEach { (hookId, hook) ->
            observers.getOrPut(hookId) { mutableListOf() }.add(hook)
        }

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
                addState(initSpec)
                // Parity with the TS core (jsm.ts constructor: `state =
                // config.init.from`, the pseudo-state for a string init):
                // the machine starts at the pseudo-state and the init
                // lifecycle's state-change step (slot 6) moves it to
                // `spec.init`. A veto BEFORE slot 6 therefore leaves the
                // machine at the pre-init pseudo-state 'none' (TS probe:
                // `new SM({init:'A',...,methods:{onBeforeTransition:()=>false}}).state`
                // === 'none'), while a veto AFTER slot 6 leaves it at the
                // init state (TS probe with an onEnterState veto: 'A').
                state = PSEUDO_STATE
                runLifecycle(INIT_EVENT, PSEUDO_STATE, initSpec)
            }
            is InitTransition -> {
                val name = initSpec.name
                val to = initSpec.to ?: ""
                val from = initSpec.from ?: PSEUDO_STATE
                if (initSpec.from != null) addState(initSpec.from)
                map.getOrPut(from) { mutableMapOf() }[name] = to
                // The destination is a known state even when the init
                // lifecycle is vetoed (TS probe: a halted custom init still
                // lists `to` in allStates()).
                addState(to)
                // Parity with the TS core: the machine starts at the custom
                // init's `from` (the pseudo-state 'none' when absent) and
                // the init lifecycle's state-change step moves it to `to`.
                // A veto before that step leaves the state at `from`
                // (TS probe: {name:'boot',from:'booting',to:'complete'}
                // halted at onBeforeTransition -> 'booting'; {name:'boot',
                // to:'A'} halted -> 'none'), a veto after it leaves the
                // state at `to`. The lifecycle result is deliberately not
                // consulted: halting is expressed through the state.
                state = from
                runLifecycle(name, from, to)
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
    fun can(event: String): Boolean = !pending &&
        (map[state]?.containsKey(event) == true || wildcard.containsKey(event))

    /** The negation of [can]. */
    fun cannot(event: String): Boolean = !can(event)

    /**
     * Attaches a dynamic hook under [hookId] (parity with the TypeScript
     * core's `observe`). Observers ACCUMULATE: several observers on the same
     * id all run, in attach order, and the boolean `false` returned by any of
     * them halts the transition before the later observers run (TS probe:
     * `observe('onBeforeGo', a)` + `observe('onBeforeGo', b)` -> both run in
     * registration order; `a` returning false stops the queue before `b`).
     */
    fun observe(hookId: String, hook: (LifecycleContext) -> Any?) {
        observers.getOrPut(hookId) { mutableListOf() }.add(hook)
    }

    /**
     * Runs the event. Throws [InvalidTransition] when unavailable (state
     * unchanged) or [PendingTransition] when another transition is still in
     * progress (reentrant fire from inside a lifecycle hook — parity with the
     * TS core's "transition is invalid while previous transition is still in
     * progress"); otherwise runs the lifecycle and returns `true`, or returns
     * `false` when a hook halts the transition.
     */
    fun fire(event: String): Boolean {
        val resolved = map[state]?.get(event) ?: wildcard[event]
            ?: throw InvalidTransition(event, state)
        // Parity with the TS core's transit() ordering: an unresolved
        // destination is an invalid transition first; the pending guard is
        // checked after resolution (jsm.ts transit: `if (!to) ...` before
        // `if (this.isPending()) ...`).
        if (pending) throw PendingTransition(event, state)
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
     *
     * The queue runs with the [pending] flag set (parity with the TS core's
     * `beginTransit`/`endTransit`/`failTransit` around `observeEvents`), so
     * `can()` is false and reentrant `fire()` throws for the whole queue —
     * including the implicit init transition at construction (TS probe:
     * `isPending()` is true inside an init hook). The flag is cleared even
     * when a hook throws.
     */
    private fun runLifecycle(event: String, from: String, to: String): Boolean {
        val changed = from != to
        val context = LifecycleContext(event, from, to, event)

        pending = true
        try {
            fun runHook(hookId: String): Boolean {
                val hooks = observers[hookId] ?: return true
                // all observers run in attach order; the first `false` halts
                // the queue before the later observers run (TS probe D14b)
                return hooks.all { it(context) != false }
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
        } finally {
            pending = false
        }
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
