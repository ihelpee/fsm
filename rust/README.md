# ihelpee-fsm

Rust implementation of the [fsm](https://github.com/ihelpee/fsm) finite state
machine. `ihelpee-fsm` reads the language-neutral spec (`spec/`) and passes the
shared contract tests (`contracts/`), so a machine behaves exactly the same in
Rust as it does in every other ecosystem of the project.

```rust
use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};

let spec = Spec {
    init: InitSpec::Name("green".into()),
    transitions: vec![
        Transition { name: "warn".into(),  from: Some(FromSpec::One("green".into())),  to: Some("yellow".into()) },
        Transition { name: "panic".into(), from: Some(FromSpec::One("yellow".into())), to: Some("red".into()) },
        Transition { name: "calm".into(),  from: Some(FromSpec::One("red".into())),    to: Some("yellow".into()) },
        Transition { name: "clear".into(), from: Some(FromSpec::One("yellow".into())), to: Some("green".into()) },
    ],
    callbacks: Default::default(),
    data: Default::default(),
};

let mut machine = Machine::new(&spec)?;
assert!(machine.is("green"));

machine.fire("warn")?;
assert!(machine.is("yellow"));

assert!(machine.can("panic"));
assert!(machine.can("clear")); // both events come from "yellow"
assert!(machine.cannot("warn")); // "warn" is only available from "green"
```

## Installation

Not published yet (crates.io TBD). Until then, depend on it from the
repository path or git:

```toml
[dependencies]
ihelpee-fsm = { path = "path/to/fsm/rust" }
# or: ihelpee-fsm = { git = "https://github.com/ihelpee/fsm" }
```

The crate only needs `serde` and `serde_json`, and `Spec`/`Transition`/
`FromSpec`/`InitSpec` derive both `Serialize` and `Deserialize`.

## Quick start

Build a machine from a `Spec`, then fire events by name:

```rust
use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};

let spec = Spec {
    init: InitSpec::Name("green".into()),
    transitions: vec![
        Transition { name: "warn".into(),  from: Some(FromSpec::One("green".into())),  to: Some("yellow".into()) },
        Transition { name: "panic".into(), from: Some(FromSpec::One("yellow".into())), to: Some("red".into()) },
        Transition { name: "calm".into(),  from: Some(FromSpec::One("red".into())),    to: Some("yellow".into()) },
        Transition { name: "clear".into(), from: Some(FromSpec::One("yellow".into())), to: Some("green".into()) },
    ],
    callbacks: Default::default(),
    data: Default::default(),
};

let mut machine = Machine::new(&spec)?;

assert!(machine.is("green"));
assert!(machine.can("warn"));
assert!(machine.cannot("panic"));

machine.fire("warn")?;  // green -> yellow
assert!(machine.is("yellow"));
assert!(machine.can("panic"));

machine.fire("panic")?; // yellow -> red
assert!(machine.is("red"));
assert!(machine.cannot("warn"));
```

## Transitions

A `Transition` names an event (`name`) and where it applies. Its `from` field
is a `FromSpec`:

- `FromSpec::One("green")` — from a single state;
- `FromSpec::Many(vec![...])` — from a list of states;
- `from: None` (or the literal `"*"`) — wildcard: available from *any* state;
- `to: None` (or the literal `"*"`) — destination is the current state: a
  no-op transition that runs the lifecycle but never changes state.

The same event name can be declared from several states, each with its own
destination (a state-specific mapping always wins over the wildcard):

```rust
use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};

let mut machine = Machine::new(&Spec {
    init: InitSpec::Name("none".into()),
    transitions: vec![
        Transition { name: "start".into(), from: Some(FromSpec::One("none".into())),  to: Some("green".into()) },
        // warn is available from both green and red
        Transition { name: "warn".into(),  from: Some(FromSpec::Many(vec!["green".into(), "red".into()])), to: Some("yellow".into()) },
        // stop works from every state, including "stopped" itself (no-op)
        Transition { name: "stop".into(),  from: None, to: Some("stopped".into()) },
    ],
    callbacks: Default::default(),
    data: Default::default(),
})?;

assert!(machine.can("start"));
assert!(machine.cannot("warn"));

machine.fire("start")?;      // none -> green
assert!(machine.can("warn"));

machine.fire("warn")?;       // green -> yellow
assert!(machine.can("stop"));
assert!(machine.cannot("warn"));

machine.fire("stop")?;       // wildcard: any state -> stopped
assert!(machine.is("stopped"));
machine.fire("stop")?;       // stopped -> stopped: no-op, still succeeds
assert!(machine.is("stopped"));
```

## Inspecting: `can`, `cannot`, `is`, and introspection

- `state()` — the current state, as `&str`;
- `is(target)` — whether the current state equals `target`;
- `can(event)` / `cannot(event)` — whether the event is available from the
  current state (state-specific mapping first, then wildcard; unknown events
  are never available);
- `transitions()` — events available from the current state, sorted;
- `all_states()` / `all_transitions()` — every state / event the machine
  knows about, sorted.

```rust
# use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};
# let machine = Machine::new(&Spec {
#     init: InitSpec::Name("green".into()),
#     transitions: vec![
#         Transition { name: "warn".into(),  from: Some(FromSpec::One("green".into())),  to: Some("yellow".into()) },
#         Transition { name: "panic".into(), from: Some(FromSpec::One("yellow".into())), to: Some("red".into()) },
#     ],
#     callbacks: Default::default(),
#     data: Default::default(),
# })?;
assert!(machine.is("green"));
assert!(!machine.is("yellow"));

assert!(machine.can("warn"));
assert!(machine.cannot("panic"));
assert_eq!(machine.transitions(), vec!["warn".to_string()]);
assert_eq!(machine.all_states(), vec!["green".to_string(), "red".to_string(), "yellow".to_string()]);
assert_eq!(machine.all_transitions(), vec!["panic".to_string(), "warn".to_string()]);
```

## Firing: `fire`

`fire(event)` returns `Result<bool, InvalidTransition>`:

- `Ok(true)` — the transition ran and the machine moved (or stayed, for a
  no-op);
- `Ok(false)` — a lifecycle hook vetoed the transition (see [Lifecycle](#lifecycle));
- `Err(InvalidTransition)` — the event is not available from the current
  state; the state does not change. The error carries `event` and `from`.

```rust
# use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};
# let mut machine = Machine::new(&Spec {
#     init: InitSpec::Name("green".into()),
#     transitions: vec![
#         Transition { name: "warn".into(),  from: Some(FromSpec::One("green".into())),  to: Some("yellow".into()) },
#         Transition { name: "panic".into(), from: Some(FromSpec::One("yellow".into())), to: Some("red".into()) },
#     ],
#     callbacks: Default::default(),
#     data: Default::default(),
# })?;
match machine.fire("panic") {
    Err(e) => println!("{} is invalid in state {}", e.event, e.from), // invalid in state green
    Ok(_) => unreachable!(),
}
assert!(machine.is("green")); // state unchanged
```

## Lifecycle

Every `fire` runs a fixed 12-slot hook queue (contract v2), regardless of
which hooks a spec registered:

| #  | Hook id            | Fires when                        |
|----|--------------------|-----------------------------------|
| 1  | `onBeforeTransition` | always                          |
| 2  | `onBefore<Event>`   | always                           |
| 3  | `onLeaveState`      | from ≠ to                        |
| 4  | `onLeave<State>`    | from ≠ to, state = from          |
| 5  | `onTransition`      | always                           |
| 6  | — *state change* —  | from ≠ to                        |
| 7  | `onEnterState`      | from ≠ to                        |
| 8  | `onEnter<State>`    | from ≠ to, state = to            |
| 9  | `on<State>`         | from ≠ to, state = to            |
| 10 | `onAfterTransition` | always                           |
| 11 | `onAfter<Event>`    | always                           |
| 12 | `on<Event>`         | always                           |

A **halt**: any hook returning `Some(false)` stops the queue immediately and
`fire` returns `Ok(false)`. Halts before step 6 leave the state unchanged;
halts after it mean the state has already changed — parity with the
TypeScript core. A hook returning `None` (or anything but `false`) lets the
transition continue.

`spec.callbacks` registers hooks declaratively (`family -> target -> events`).
For programmatic hooks, use `observe(hook_id, hook)`: a `Hook` is a closure
receiving a `Lifecycle` context (`event`, `from`, `to`, `transition`):

```rust
use ihelpee_fsm::{FromSpec, Hook, InitSpec, Machine, Spec, Transition};
use std::cell::RefCell;
use std::rc::Rc;

let mut machine = Machine::new(&Spec {
    init: InitSpec::Name("green".into()),
    transitions: vec![
        Transition { name: "warn".into(), from: Some(FromSpec::One("green".into())), to: Some("yellow".into()) },
    ],
    callbacks: Default::default(),
    data: Default::default(),
})?;

// log the firing order of the hooks we care about
let log = Rc::new(RefCell::new(Vec::new()));
let observed = log.clone();
let hook: Hook = Box::new(move |lc| {
    observed.borrow_mut().push(format!("{} {} -> {}", lc.event, lc.from, lc.to));
    None // returning None lets the transition continue
});
machine.observe("onTransition", hook);

machine.fire("warn")?;
assert_eq!(*log.borrow(), vec!["warn green -> yellow".to_string()]);
```

A veto works the same way — return `Some(false)` from any observed hook to
halt the transition before the state changes:

```rust
# use ihelpee_fsm::{FromSpec, Hook, InitSpec, Machine, Spec, Transition};
# let mut machine = Machine::new(&Spec {
#     init: InitSpec::Name("green".into()),
#     transitions: vec![
#         Transition { name: "warn".into(), from: Some(FromSpec::One("green".into())), to: Some("yellow".into()) },
#     ],
#     callbacks: Default::default(),
#     data: Default::default(),
# })?;
let veto: Hook = Box::new(|_| Some(false));
machine.observe("onBeforeWarn", veto);

assert!(!machine.fire("warn").unwrap()); // halted by the hook
assert!(machine.is("green"));            // state unchanged
```

## Data

`spec.data` carries arbitrary JSON key/value pairs. `data()` returns a copy
of the map (`BTreeMap<String, serde_json::Value>`), and it survives
transitions:

```rust
use ihelpee_fsm::{FromSpec, InitSpec, Machine, Spec, Transition};
use serde_json::json;

let mut machine = Machine::new(&Spec {
    init: InitSpec::Name("A".into()),
    transitions: vec![
        Transition { name: "step".into(), from: Some(FromSpec::One("A".into())), to: Some("B".into()) },
    ],
    callbacks: Default::default(),
    data: [("author".to_string(), json!("fsm"))].into_iter().collect(),
})?;

assert_eq!(machine.data().get("author"), Some(&json!("fsm")));

machine.fire("step")?;
assert!(machine.is("B"));
assert_eq!(machine.data().get("author"), Some(&json!("fsm"))); // still there
```

## Custom init

`init` is either a state name (`InitSpec::Name`) — the machine starts there
after an implicit `init` transition — or a custom init transition
(`InitSpec::Transition`) that fires at construction, with TypeScript-core
parity: `name` defaults to `"init"`, `from` defaults to `"none"`, and `to`
(required) is the resulting initial state. The custom init runs the full
lifecycle, exactly like an ordinary transition.

```rust
use ihelpee_fsm::{InitSpec, Machine, Spec};

let machine = Machine::new(&Spec {
    init: InitSpec::Transition {
        name: Some("boot".into()),
        from: Some("booting".into()),
        to: Some("ready".into()),
    },
    transitions: vec![],
    callbacks: Default::default(),
    data: Default::default(),
})?;

assert!(machine.is("ready"));
assert_eq!(machine.all_states(), vec!["booting".to_string(), "ready".to_string()]);
assert_eq!(machine.all_transitions(), vec!["boot".to_string()]);
```

## Parsing a `Spec` from JSON

`Spec`, `Transition`, `FromSpec` and `InitSpec` all derive serde, so a machine
spec can be read straight from JSON (the same shape as `spec/examples/*.json`
in the repository):

```rust
use ihelpee_fsm::{Machine, Spec};

let json = r#"{
  "init": "green",
  "transitions": [
    { "name": "warn",  "from": "green",  "to": "yellow" },
    { "name": "panic", "from": "yellow", "to": "red" },
    { "name": "calm",  "from": "red",    "to": "yellow" },
    { "name": "clear", "from": "yellow", "to": "green" }
  ],
  "data": { "author": "fsm" }
}"#;

let spec: Spec = serde_json::from_str(json)?;
let mut machine = Machine::new(&spec)?;
assert!(machine.is("green"));
assert!(machine.can("warn"));

machine.fire("warn")?;
assert!(machine.is("yellow"));
```

`from` accepts a single string or a list of strings; omitting it makes the
transition a wildcard. Omitting `to` (or using `"*"`) makes it a no-op.
`callbacks` and `data` are optional.

## Tests

```sh
cd rust
cargo test
```

Or from the repository root, without a local toolchain:

```sh
docker compose -f rust/docker-compose.yml up --build --abort-on-container-exit
```

The suite runs the v2 contract fixtures from `spec/examples/` plus the
portable behaviour suite, covering state, `can`/`cannot`, `is`, `fire`
errors, wildcard and no-op transitions, the full lifecycle queue, halt
semantics, data and custom init.

## Part of fsm

`ihelpee-fsm` is the Rust implementation of [fsm](https://github.com/ihelpee/fsm),
a multi-language finite state machine project: one language-neutral spec and
one shared contract, implemented idiomatically across ecosystems. See the
[project README](../README.md) and the
[contract v2 semantics](../contracts/README.md).

## License

Apache-2.0. See [LICENSE](../LICENSE).