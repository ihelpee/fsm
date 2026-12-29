# fsm — Kotlin

A finite state machine for the JVM, built from a plain specification map.
This is the Kotlin implementation of [fsm](https://github.com/ihelpee/fsm):
it reads the same language-neutral spec as every other implementation in the
project and passes the same shared contract tests (`contracts/`), so a machine
declared once behaves identically in TypeScript, Kotlin and the other ports.

```kotlin
val machine = Machine(
    mapOf(
        "init" to "green",
        "transitions" to listOf(
            mapOf("name" to "warn",  "from" to "green",  "to" to "yellow"),
            mapOf("name" to "panic", "from" to "yellow", "to" to "red"),
            mapOf("name" to "calm",  "from" to "red",    "to" to "yellow"),
            mapOf("name" to "clear", "from" to "yellow", "to" to "green"),
        ),
    )
)

check(machine.state == "green")
machine.fire("warn")          // green -> yellow
check(machine.can("panic"))   // panic is available from yellow
check(!machine.can("warn"))   // warn is a green-state event — not from yellow
```

## Installation

The artifact is planned as **`io.github.ihelpee:fsm`** and has **not been
published to Maven Central yet**. Until the first release, consume the module
locally — from a composite build, a multi-project build, or by dropping the
`src/main/kotlin` sources into your project:

```kotlin
// settings.gradle.kts
includeBuild("path/to/fsm-core/kotlin")
```

```kotlin
// build.gradle.kts
dependencies {
    implementation("io.github.ihelpee:fsm")
}
```

Once published, the coordinates will be:

```xml
<dependency>
  <groupId>io.github.ihelpee</groupId>
  <artifactId>fsm</artifactId>
  <version>0.2.0</version>
</dependency>
```

Requires JVM 21+ (the build pins the Kotlin 2.x JVM toolchain to 21).

## Quick start

A machine is a spec map plus a `Machine` constructor. `init` names the starting
state; every entry in `transitions` declares an event, the state(s) it fires
from and where it goes:

```kotlin
val machine = Machine(
    mapOf(
        "init" to "green",
        "transitions" to listOf(
            mapOf("name" to "warn",  "from" to "green",  "to" to "yellow"),
            mapOf("name" to "panic", "from" to "yellow", "to" to "red"),
            mapOf("name" to "calm",  "from" to "red",    "to" to "yellow"),
            mapOf("name" to "clear", "from" to "yellow", "to" to "green"),
        ),
    )
)

machine.state            // "green"
machine.fire("warn")    // true — green -> yellow
machine.can("panic")    // true — yellow -> red is available
machine.can("calm")     // false — calm is a red-state event
```

`fire` returns `true` when the transition completes and `false` when a hook
halts it (see [Lifecycle](#lifecycle)).

## Transitions

Each transition is a map with `name`, `from` and `to`:

```kotlin
mapOf("name" to "step", "from" to "A", "to" to "B")
```

**`from`** accepts a single state or a list — the transition is registered for
every listed state:

```kotlin
mapOf("name" to "warn", "from" to listOf("green", "red"), "to" to "yellow")
```

Omitting `from` (or using the wildcard `"*"`) registers the event from **any
state**:

```kotlin
mapOf("name" to "stop", "to" to "stopped")            // no from: any state
mapOf("name" to "stop", "from" to "*", "to" to "stopped") // same, explicit
```

A state-specific mapping always wins over the wildcard for the same event
name.

**`to`** accepts a destination state or the wildcard `"*"`; omitting `to` is
the same as `"*"`. Both mean **no-op**: the event is valid from the source
state, the lifecycle runs, but the machine stays where it is:

```kotlin
mapOf("name" to "stay", "from" to "A", "to" to "*")  // stays in A
mapOf("name" to "stay", "from" to "A")               // same, no to
```

Every declared destination becomes a known state at construction, so
`allStates()` lists states that only ever appear as `to`.

## Inspecting: state, `is`, `can`/`cannot`, introspection

```kotlin
machine.state                     // current state, starts at spec.init
machine.`is`("green")             // true when the current state equals the target
machine.can("warn")               // true when the event is available now
machine.cannot("panic")           // negation of can
machine.transitions()             // events available from the current state, sorted
machine.allStates()               // every state declared, sorted
machine.allTransitions()          // every event declared, sorted
```

Notes:

- `is` is a Kotlin keyword — call it with backticks: ``machine.`is`("green")``.
- `can`/`cannot` answer for the **current** state: a state-specific mapping
  wins, otherwise the wildcard `"*"` mapping is consulted. Unknown events are
  never available and never crash — `can` just returns `false`.
- The Kotlin port starts from the declared states: the pseudo-state `'none'`
  the TypeScript core uses as the implicit `init` origin is not listed in
  `allStates()`, and the implicit `init` event is not part of
  `allTransitions()`. A documented parity decision of this port.

## Firing: `fire`

```kotlin
machine.fire("warn")  // Boolean
```

- resolves the destination — state-specific mapping first, then wildcard;
- runs the lifecycle hooks (below);
- moves to the destination and returns `true`;
- returns `false` when a hook halts the transition (state depends on where
  the halt happened);
- throws `InvalidTransition` when no mapping exists — the state does not
  change.

```kotlin
machine.fire("panic")  // InvalidTransition: no panic from green
```

## Lifecycle

Every transition runs the same fixed queue of lifecycle hooks, in this order
(the contract v2 queue of the TypeScript core):

| #  | Hook id             | Fires when                          |
|----|---------------------|-------------------------------------|
| 1  | `onBeforeTransition`| always                              |
| 2  | `onBefore<Event>`   | always                              |
| 3  | `onLeaveState`      | from ≠ to                           |
| 4  | `onLeave<State>`    | from ≠ to, state = from             |
| 5  | `onTransition`      | always                              |
| 6  | — state change —    | from ≠ to                           |
| 7  | `onEnterState`      | from ≠ to                           |
| 8  | `onEnter<State>`    | from ≠ to, state = to               |
| 9  | `on<State>`         | from ≠ to, state = to               |
| 10 | `onAfterTransition` | always                              |
| 11 | `onAfter<Event>`    | always                              |
| 12 | `on<Event>`         | always                              |

Hooks are declared in the spec's `callbacks` map — a target-to-event(s) list
per family — and attached either in the constructor (they then also run during
construction, for the implicit `init` transition) or later via
[`observe`](#observers):

```kotlin
val fired = mutableListOf<String>()

val machine = Machine(
    mapOf(
        "init" to "closed",
        "transitions" to listOf(
            mapOf("name" to "open", "from" to "closed", "to" to "opened"),
        ),
        "callbacks" to mapOf(
            "onBefore" to mapOf("*" to "open"),
            "onEnter" to mapOf("opened" to "open"),
        ),
    )
)

machine.observe("onBeforeOpen") { ctx -> fired += ctx.event } // LifecycleContext
machine.observe("onEnterOpened") { fired += "onEnterOpened" }

machine.fire("open")  // fired == ["open", "onEnterOpened"]
```

The `"*"` target of a family matches any event; an explicit target matches
that event or that state. Hook ids camelize their target: event `open` →
`onBeforeOpen`, state `closed` → `onLeaveClosed`, event `do-with-dash` →
`onBeforeDoWithDash`.

Every hook receives a `LifecycleContext`:

```kotlin
class LifecycleContext(
    val event: String,      // the event being fired
    val from: String,       // the state it was fired from
    val to: String,         // the destination
    val transition: String, // == event, parity with the TypeScript core
)
```

**Halt**: a hook returning the boolean `false` stops the queue — later hooks do
not run and `fire` returns `false`. A halt before step 6 leaves the state
unchanged; a halt after it leaves the state already changed. Anything else
(including `true`) lets the transition continue.

## Data

`spec.data` is carried through as a read-only map:

```kotlin
val machine = Machine(
    mapOf(
        "init" to "A",
        "data" to mapOf("retries" to 3),
        "transitions" to listOf(mapOf("name" to "go", "from" to "A", "to" to "B")),
    )
)

machine.data["retries"]  // 3
```

## Observers

`observe(hookId, hook)` attaches a hook after construction. It replaces any
default no-op for that id; when the event fires and the lifecycle reaches the
hook's slot, the observer runs (and can still halt by returning `false`):

```kotlin
machine.observe("onTransition") { ctx -> println("${ctx.from} -> ${ctx.to}") }
```

Hook ids are camelized the same way as callbacks: observe `onBeforeOpen` for
event `open`, `onEnterOpened` for state `opened`, `onBeforeDoWithDash` for
event `do-with-dash`.

## Custom init transition

Instead of a state name, `init` can be an object `{ name, from, to }`. The
machine registers that transition and runs its **full lifecycle during
construction** — which is why its hooks must be attached via the constructor,
not via `observe`:

```kotlin
val machine = Machine(
    mapOf(
        "init" to mapOf("name" to "boot", "from" to "booting", "to" to "complete"),
        "transitions" to emptyList<Map<String, Any?>>(),
    ),
    hooks = mapOf(
        "onAfterBoot" to { println("booted") },
    ),
)

machine.state        // "complete" — the boot transition ran at construction
machine.allStates()  // ["booting", "complete"]
```

`from` defaults to the pseudo-state `'none'`; `to` defaults to the state the
machine ends up in. At least one of `from`/`to` is required, and `name` is
required.

With a plain string `init`, construction fires the implicit `init` transition
from the pseudo-state `'none'`; hooks only run if their callback families list
the `init` event.

## Exceptions

- `InvalidTransition(event, fromState)` — thrown by `fire` when the event is
  unavailable in the current state; the state is unchanged. The exception
  carries the offending `event` and `fromState`.
- `IllegalArgumentException` — invalid `init`: empty or missing state name, or
  a custom init object without `name` (or without both `from` and `to`).
- `IllegalStateException` — malformed spec: a `from` that is neither a string
  nor a list.
- `IllegalArgumentException` — an empty `from` list (the engine guards it with
  `require(...)`).
- Exceptions thrown by hooks are **not** swallowed — `fire` propagates them.

## Tests

The suite runs the shared contract fixtures (`spec/examples/*.json`, runner
v2 per `contracts/README.md`) plus a portable behaviour suite mirroring the
TypeScript origin tests.

With Gradle, from the `kotlin/` directory:

```sh
gradle test
```

Or from the repository root, without a local toolchain (Docker builds the
`gradle:8.10-jdk21` image and runs the same suite):

```sh
docker compose -f kotlin/docker-compose.yml up --build --abort-on-container-exit
```

## Part of fsm

This is the Kotlin implementation of the [fsm](https://github.com/ihelpee/fsm)
multi-language project. The machine spec (`spec/`) and the contract tests
(`contracts/`) are shared across implementations — the TypeScript core is the
reference, and this port keeps behavioral parity with it (including its
camelization and halt semantics), documenting every intentional deviation in
the test suite.

## License

[Apache-2.0](LICENSE)