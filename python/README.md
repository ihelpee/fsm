# ihelpee-fsm

A tiny, dependency-free finite state machine for Python, driven by a
declarative spec. Part of [fsm](https://github.com/ihelpee/fsm), a multi-language
project with one language-neutral contract (v2) shared by every port.

```python
from ihelpee_fsm import Machine

machine = Machine({
    "init": "green",
    "transitions": [
        {"name": "warn",  "from": "green",  "to": "yellow"},
        {"name": "panic", "from": "yellow", "to": "red"},
        {"name": "calm",  "from": "red",    "to": "yellow"},
        {"name": "clear", "from": "yellow", "to": "green"},
    ],
})

machine.fire("warn")        # True — moved to "yellow"
machine.state               # "yellow"
machine.can("panic")        # True
machine.cannot("clear")     # True

machine.fire("panic")       # True — moved to "red"

machine.can("clear")        # False — "clear" only applies to "yellow"
```

## Installation

```bash
pip install ihelpee-fsm
```

> Not published on PyPI yet. Until then, install from a local checkout:

```bash
cd python
pip install .
```

Or build the wheel/sdist with [hatch](https://hatch.pypa.io) and install it:

```bash
pip install hatch
hatch build        # produces dist/ihelpee_fsm-<version>-py3-none-any.whl
pip install dist/ihelpee_fsm-*.whl
```

Requires Python 3.9+ and has no runtime dependencies.

## Quick start

Build a machine from a spec dict. The `init` key names the starting state;
each transition maps an event (`name`) to a destination (`to`), scoped by the
state(s) it applies to (`from`):

```python
from ihelpee_fsm import Machine

machine = Machine({
    "init": "green",
    "transitions": [
        {"name": "warn",  "from": "green",  "to": "yellow"},
        {"name": "panic", "from": "yellow", "to": "red"},
        {"name": "calm",  "from": "red",    "to": "yellow"},
        {"name": "clear", "from": "yellow", "to": "green"},
    ],
})

assert machine.state == "green"
assert machine.fire("warn") is True    # successful transition returns True
assert machine.state == "yellow"
assert machine.transitions() == ["clear", "panic"]   # events available now, sorted
```

## Transitions

`from` accepts a single state, a list of states, or the wildcard `"*"`
(any state). A missing `from` also means "any state":

```python
machine = Machine({
    "init": "stopped",
    "transitions": [
        {"name": "start", "from": "stopped", "to": "running"},
        {"name": "pause", "from": "running", "to": "paused"},
        {"name": "stop",  "from": "*", "to": "stopped"},   # wildcard source
    ],
})

machine.fire("start")   # stopped -> running
machine.fire("stop")    # running -> stopped (stop works from any state)
```

`to: "*"` is a no-op: the event runs its lifecycle but the machine stays in
its current state. Omitting `to` entirely is the same thing:

```python
machine = Machine({
    "init": "A",
    "transitions": [
        {"name": "step", "from": "A", "to": "B"},
        {"name": "noop", "from": "*"},     # no `to` -> no-op
        {"name": "stay", "to": "*"},       # `to: '*'` -> no-op from any state
    ],
})

machine.fire("step")    # A -> B
machine.fire("noop")    # stays in B, returns True
machine.fire("stay")    # stays in B, returns True
```

## Introspection: `can`, `cannot`, `is_state`

```python
machine = Machine({
    "init": "green",
    "transitions": [
        {"name": "warn",  "from": "green",  "to": "yellow"},
        {"name": "panic", "from": "yellow", "to": "red"},
    ],
})

machine.can("warn")        # True
machine.can("panic")       # False — not declared for "green"
machine.cannot("panic")    # True
machine.is_state("green")  # True
machine.is_state("yellow") # False
```

Availability is per event name: an event declared for *another* state is
still "available" to `can()` — the rejection happens at `fire()` time.
Unknown events are never available and never crash `can()`.

## Firing: `fire()` and `InvalidTransition`

`fire(event)` returns `True` when the transition ran (moved or no-op), or
`False` when a lifecycle hook halted it. When the event is not available
from the current state, it raises `InvalidTransition` and the state does
not change:

```python
from ihelpee_fsm import InvalidTransition, Machine

machine = Machine({"init": "A", "transitions": [{"name": "step", "from": "A", "to": "B"}]})

try:
    machine.fire("nope")
except InvalidTransition as exc:
    exc.event       # "nope"
    exc.from_state  # "A"

assert machine.state == "A"   # unchanged
```

## Lifecycle and callbacks

Every `fire()` runs a fixed queue of hooks — the 12-step lifecycle of the
fsm contract v2. Hooks are declared in the spec via `callbacks`; each family
maps targets to events:

```json
"callbacks": {
  "<family>": { "<target>": "<event>" | ["<event>", ...] }
}
```

The queue, in order:

| #  | Family              | Fires when               |
|----|---------------------|--------------------------|
| 1  | `onBeforeTransition`| always                   |
| 2  | `onBefore`          | always                   |
| 3  | `onLeaveState`      | from ≠ to                |
| 4  | `onLeave`           | from ≠ to, state = from  |
| 5  | `onTransition`      | always                   |
| 6  | — state change —    | from ≠ to                |
| 7  | `onEnterState`      | from ≠ to                |
| 8  | `onEnter`           | from ≠ to, state = to    |
| 9  | `onState`           | from ≠ to, state = to    |
| 10 | `onAfterTransition` | always                   |
| 11 | `onAfter`           | always                   |
| 12 | `on`                | always                   |

Hook ids camelize their target: event `open` becomes `onBeforeOpen`, state
`closed` becomes `onLeaveClosed`. Each hook receives the lifecycle context
`{event, from, to, transition}`:

```python
machine = Machine({
    "init": "closed",
    "transitions": [{"name": "open", "from": "closed", "to": "opened"}],
    "callbacks": {
        "onBefore": {"open": "open"},
        "on": {"open": "open"},
    },
})

seen = []
machine.observe("onBeforeOpen", lambda ctx: seen.append(ctx))

machine.fire("open")
assert seen == [{"event": "open", "from": "closed", "to": "opened",
                 "transition": "open"}]
```

### Halt

When a hook returns the boolean `False`, the transition stops right there:
subsequent hooks do not run and `fire()` returns `False`. A halt before the
state-change step (6) leaves the state unchanged; after it, the state has
already changed — parity with the TypeScript core:

```python
machine = Machine({"init": "closed",
                   "transitions": [{"name": "open", "from": "closed", "to": "opened"}]})
machine.observe("onBeforeOpen", lambda ctx: False)

assert machine.fire("open") is False   # halted by the hook
assert machine.state == "closed"       # unchanged
```

Hooks returning anything else (including `True`) let the transition
continue. Exceptions raised inside hooks propagate — they are not swallowed.

### Custom init transition

`init` can also be an object `{name, from?, to}`. Instead of just naming the
starting state, construction fires the **full lifecycle** of that transition
(`from` defaults to the `"none"` pseudo-state) — useful when you need to
observe startup:

```python
order = []

def record(name):
    def hook(ctx):
        order.append(name)
    return hook

machine = Machine(
    {"init": {"name": "boot", "from": "booting", "to": "ready"},
     "transitions": [{"name": "run", "from": "ready", "to": "running"}]},
    hooks={
        "onBeforeBoot": record("onBeforeBoot"),
        "onEnterReady": record("onEnterReady"),
        "onAfterBoot": record("onAfterBoot"),
    },
)

assert machine.state == "ready"
assert order == ["onBeforeBoot", "onEnterReady", "onAfterBoot"]
```

The `hooks=` argument registers extra hooks by id before construction, so
they see the init lifecycle. Note that, unlike the TypeScript core, the
Python port requires an explicit `init` and runs no implicit `init`
transition at construction — parity with the Go/Ruby ports.

## Data

`data` from the spec is exposed as a plain, mutable dict on the machine:

```python
machine = Machine({
    "init": "A",
    "transitions": [{"name": "step", "from": "A", "to": "B"}],
    "data": {"value": 42, "name": "fsm"},
})

assert machine.data["value"] == 42
machine.data["value"] = 99
```

Each instance gets its own copy of `data` — machines built from the same
spec dict are fully independent.

## Observing hooks: `observe()`

`observe(hook_id, hook)` attaches an extra hook to a queue step. Hook ids
are camelized like the rest of the lifecycle: dashed or underscored names
become camelCase (`"do-with-dash"` → `onBeforeDoWithDash`), matching the
TypeScript core:

```python
machine = Machine({
    "init": "has-dash",
    "transitions": [{"name": "do-with-dash", "from": "has-dash", "to": "done"}],
})

fired = []
machine.observe("onBeforeDoWithDash", lambda ctx: fired.append("before"))
machine.observe("onAfterDoWithDash", lambda ctx: fired.append("after"))

machine.fire("do-with-dash")
assert fired == ["before", "after"]
```

## Exceptions

| Exception          | When                                                        |
|--------------------|-------------------------------------------------------------|
| `InvalidTransition`| `fire()` on an event unavailable from the current state; the state does not change. Carries `.event` and `.from_state`. |
| `ValueError`       | Invalid spec: missing `init`, empty `to`/`from` list, unknown callbacks family. |
| *(propagated)*     | Exceptions raised inside hooks surface from `fire()` unchanged. |

## Testing

From the `python/` directory:

```bash
pip install pytest .
pytest tests/
```

Or from the repository root, through Docker (builds the image and runs the
full suite):

```bash
docker compose -f python/docker-compose.yml up --build --abort-on-container-exit
```

The suite runs two tiers: the shared contract v2 fixtures
(`contracts/` + `spec/examples/*.json`) and a portable behaviour suite
ported from the TypeScript origin tests.

## Part of fsm

`ihelpee-fsm` is the Python implementation of
[fsm](https://github.com/ihelpee/fsm), a multi-language state machine
project. Machines are described by a language-neutral spec, and every port
— TypeScript, Go, Ruby, Rust, and others — passes the same contract tests,
documented in [`contracts/README.md`](../contracts/README.md).

## License

Apache-2.0