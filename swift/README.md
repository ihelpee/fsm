# IhelpeeFsm

A synchronous finite state machine for Swift, faithful to the
[language-neutral fsm contract](../contracts/README.md) (v2) and to the
TypeScript reference core. One spec dictionary in, a small idiomatic API out:
`state`, `is`, `can`/`cannot`, `fire`, the full 12-step lifecycle queue with
veto semantics, and `data`.

```swift
import IhelpeeFsm

let machine = try Machine(spec: [
    "init": "green",
    "transitions": [
        ["name": "warn",  "from": "green",  "to": "yellow"],
        ["name": "panic", "from": "yellow", "to": "red"],
        ["name": "calm",  "from": "red",    "to": "yellow"],
        ["name": "clear", "from": "yellow", "to": "green"],
    ],
])

machine.state            // "green"
try machine.fire("warn") // true — the machine is now "yellow"
machine.can("panic")     // true
try machine.fire("panic")
```

## Installation

IhelpeeFsm is a Swift Package. The package manifest lives in `swift/` of the
[fsm repository](https://github.com/ihelpee/fsm), so the target is
`swift` relative to the package root.

In Xcode: **File → Add Package Dependencies…**, enter
`https://github.com/ihelpee/fsm`, and add the **IhelpeeFsm** library product
(the package is discovered under the `swift/` subdirectory).

Or in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/ihelpee/fsm", from: "0.1.0"),
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [.product(name: "IhelpeeFsm", package: "fsm")]
    ),
]
```

Then `import IhelpeeFsm`.

## Quick start

A traffic light built straight from a spec dictionary:

```swift
let machine = try Machine(spec: [
    "init": "green",
    "transitions": [
        ["name": "warn",  "from": "green",  "to": "yellow"],
        ["name": "panic", "from": "yellow", "to": "red"],
        ["name": "calm",  "from": "red",    "to": "yellow"],
        ["name": "clear", "from": "yellow", "to": "green"],
    ],
])

machine.state                  // "green"
machine.is("green")            // true
machine.can("warn")            // true
machine.can("panic")           // false — "panic" is not available from "green"

_ = try machine.fire("warn")   // true; state is now "yellow"
machine.can("panic")           // true
```

## Transitions

Each transition is `{ "name": <event>, "from": <state or [states]>, "to": <state> }`.

- **`from` as a string or a list** — the event applies from each listed state:

  ```swift
  ["name": "warn", "from": ["green", "red"], "to": "yellow"]
  ```

- **`from: "*"` (or a missing `from`)** — the event applies from every state:

  ```swift
  ["name": "stop", "from": "*", "to": "stopped"]
  // same as: ["name": "stop", "to": "stopped"]
  ```

- **`to: "*"` (or a missing `to`)** — a no-op transition: the destination
  resolves to the current state at fire time. Both shapes are accepted; the
  explicit `"*"` form is what the spec schema uses:

  ```swift
  ["name": "stay", "from": "A", "to": "*"]
  try machine.fire("stay") // returns true; the state does not change
  ```

- The same event name may be declared from several states, each with its own
  destination:

  ```swift
  ["name": "eat", "from": "hungry",     "to": "satisfied"],
  ["name": "eat", "from": "satisfied",  "to": "full"],
  ["name": "eat", "from": "full",       "to": "sick"],
  ```

`transitions()` lists the events available from the current state, sorted;
`allStates()` and `allTransitions()` list every state and every event
declared, sorted. The wildcard pseudo-states `"*"` and `"none"` count as
known states, as in the TypeScript core.

## Introspection: `is`, `can`, `cannot`

```swift
machine.is("green")        // true when the current state is "green"
machine.can("warn")        // true when "warn" is available from the current state
machine.cannot("panic")    // the negation of can("panic")
```

Unknown events never crash a query: `can("jibber")` is simply `false`.

## Firing events

`fire` runs the event through the lifecycle and moves the machine:

```swift
try machine.fire("warn") // -> true, state changed
```

- **Invalid event** — when the event has no mapping from the current state,
  `fire` throws `InvalidTransition` (carrying `event` and `fromState`) and
  leaves the state unchanged:

  ```swift
  do {
      try machine.fire("panic") // not available from "green"
  } catch let error as InvalidTransition {
      print(error.event)      // "panic"
      print(error.fromState)  // "green"
  }
  ```

- **Vetoed transition** — when a lifecycle hook halts the transition by
  returning `false`, `fire` returns `false`; the state depends on where the
  halt happened (see [Lifecycle](#lifecycle)).

- **Hook error** — a hook may `throw`; the error propagates through `fire`
  (lifecycle exceptions are never swallowed).

## Lifecycle

Every event runs the fixed queue defined by contract v2 — 12 slots, with the
state change at step 6:

1. `onBeforeTransition` (always)
2. `onBefore<Event>` (always)
3. `onLeaveState` (from ≠ to)
4. `onLeave<From>` (from ≠ to)
5. `onTransition` (always)
6. — state change — (from ≠ to)
7. `onEnterState` (from ≠ to)
8. `onEnter<To>` (from ≠ to)
9. `on<To>` (from ≠ to)
10. `onAfterTransition` (always)
11. `onAfter<Event>` (always)
12. `on<Event>` (always)

Attach hooks by id with `observe(hookID:hook:)`. Each hook receives the
lifecycle context and returns `false` to halt the transition, anything else
(including `nil` and `true`) to let it continue:

```swift
let machine = try Machine(spec: [
    "init": "A",
    "transitions": [["name": "step", "from": "A", "to": "B"]],
])

machine.observe(hookID: "onBeforeStep") { context in
    print("about to step: \(context.from) -> \(context.to)")
    return true // returning false would halt the transition
}

_ = try machine.fire("step")
```

The `Lifecycle` context exposes `event`, `from`, `to` and `transition`
(`event` and `transition` are the event being fired).

**Halt semantics**: when a hook returns `false`, subsequent hooks do not run
and `fire` returns `false`. A halt *before* step 6 leaves the state
unchanged; a halt *after* it means the state has already changed (parity
with the TypeScript core).

A no-op transition (`from == to`) skips the leave/enter families — only the
transition-event slots fire.

## Data

`spec.data` key/value pairs are readable through the `data` dictionary and
survive transitions:

```swift
let machine = try Machine(spec: [
    "init": "A",
    "transitions": [["name": "step", "from": "A", "to": "B"]],
    "data": ["value": 42, "author": "fsm"],
])

machine.data["value"]  as? Int      // 42
machine.data["author"] as? String   // "fsm"
```

## Observing after construction: `observe`

Hook ids camelize their target the way the TypeScript core does — words split
on `-` and `_` are joined camelCase with the first word lowercased. The event
`do-with-dash` fires the hook id `onBeforeDoWithDash`; the state
`SECOND_STATE` fires `onLeaveSecondState`.

```swift
let machine = try Machine(spec: [
    "init": "A",
    "transitions": [
        ["name": "do-with-dash", "from": "A", "to": "B"],
    ],
])

machine.observe(hookID: "onBeforeDoWithDash") { _ in
    print("do-with-dash is about to run")
}

_ = try machine.fire("do-with-dash")
```

Hooks attached this way fire unconditionally (they are not filtered by the
spec's `callbacks` event lists). Construction has already happened, so
`observe` cannot see the implicit `init` transition — see the next section.

## Custom `init`

`init` accepts three shapes:

- **a plain state name** (`"init": "green"`) — construction runs the
  implicit `init` transition from the pseudo-state `"none"` to that state;
- **an object** (`["name": "boot", "from": "booting", "to": "complete"]`) — a
  *real* transition runs during construction, firing its full lifecycle
  (enter/leave hooks included). It is also listed by `allTransitions()`.
  Omitting `from` defaults it to the pseudo-state `"none"`;
- **absent** — the machine starts and stays at the pseudo-state `"none"`,
  as the TypeScript core does.

## Observing the `init` transition

Because construction runs the init transition before `observe` can be
called, use the convenience initializer to attach hooks **before**
construction:

```swift
let machine = try Machine(spec: [
    "init": "solid",
    "transitions": [["name": "melt", "from": "solid", "to": "liquid"]],
], hooks: [
    "onSolid": [{ _ in print("entered solid") }],
    "onInit":  [{ context in print("init: none -> \(context.to)") }],
])

// prints "init: none -> solid", then "entered solid"
```

## Errors

`Machine(spec:)` throws `SpecError` for malformed specifications:

- `missingInit` — `init` has an unusable shape;
- `missingTo(name)` — a transition has an empty `to`;
- `emptyFromList(name)` — a transition has an empty `from` list.

`fire` throws `InvalidTransition` for events unavailable from the current
state.

## Testing

From the `swift/` directory:

```sh
swift test
```

The contract tests read the shared fixtures in `../spec/examples/`. From the
repository root you can also run the suite in Docker:

```sh
docker compose -f swift/docker-compose.yml up --build --abort-on-container-exit
```

## Part of fsm

IhelpeeFsm is the Swift implementation of the
[fsm](https://github.com/ihelpee/fsm) multi-language state machine project.
It reads the same language-neutral specification (`spec/`) as the other
implementations and must pass the same [contract tests](../contracts/README.md)
(`contracts/`), so its behaviour stays identical across languages.

## License

Apache-2.0. See [LICENSE](../LICENSE).