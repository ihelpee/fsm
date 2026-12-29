# fsm contracts

Language-neutral contract tests. Every implementation must pass the same
behaviour, described once here and checked per-language.

The contract is versioned. **v2 supersedes v1** (v1 covered state/can/fire/
transitions only; v2 adds the full lifecycle, halt, data and `is`). Every
implementation in this repo must pass all v2 fixtures.

## Contract v2 — semantics

An implementation reads a machine `spec` (see `spec/machine.schema.json`) and
exposes, in its own idiom:

### Core

- **state** — the current state (starts at `spec.init`);
- **is(target)** — true when the current state equals `target` (string);
- **can(event)** — true when `event` has a mapping (state-specific or
  wildcard `*`) **from the current state**. An event declared only for
  *another* state is NOT available here; `can` is state-scoped and never
  throws;
- **cannot(event)** — the negation of `can`;
- **fire(event)** — resolves the destination (state-specific mapping wins,
  then wildcard); when no mapping exists, **raises an error** and the state
  must not change. When a mapping exists, runs the lifecycle (below) and
  moves to the destination, returning `true` — or returns `false` when a
  hook halts the transition;

  > Ground-truth note: the TypeScript core's `fire` returns the **value
  returned by the last lifecycle observer** (a hook returning `42` makes
  `fire` return `42`; only the strict boolean `false` halts). Ports that
  return a strict boolean per this contract are intentional divergences.
- **transitions()** — the events available from the current state
  (state-specific plus wildcard). The TypeScript core returns them in
  declaration order, possibly with duplicates; ports SHOULD return them
  sorted and deduplicated (this contract's historical note: the core is
  the reference for content, the sorted form is the port convention);
- **allStates() / allTransitions()** — every state / every event the
  machine knows. The TypeScript core includes the pseudo-state `none` in
  allStates and the implicit `init` event in allTransitions; ports SHOULD
  include `none` and MAY omit `init` (document the choice);
- **data** — the key/value pairs of `spec.data`, readable from the machine
  (the accessor is language-idiomatic: instance properties, a map, or a
  dictionary).

### Lifecycle

`spec.callbacks` registers hooks. Shape:

```json
"callbacks": {
  "<family>": { "<target>": "<event>" | ["<event>", ...] }
}
```

A hook fires only when the event being fired is listed under its target.
Families, targets, generated hook ids and execution order (the fixed queue
of the TypeScript core):

| #  | family             | target       | hook id            | fires when            |
|----|--------------------|--------------|--------------------|-----------------------|
| 1  | `onBeforeTransition` | event or `*` | `onBeforeTransition` | always             |
| 2  | `onBefore`         | event or `*` | `onBefore<Event>`    | always              |
| 3  | `onLeaveState`     | event list   | `onLeaveState`       | from ≠ to           |
| 4  | `onLeave`          | state        | `onLeave<State>`     | from ≠ to, state = from |
| 5  | `onTransition`     | event list   | `onTransition`       | always              |
| 6  | — state change —   |              |                      | from ≠ to           |
| 7  | `onEnterState`     | event list   | `onEnterState`       | from ≠ to           |
| 8  | `onEnter`          | state        | `onEnter<State>`     | from ≠ to, state = to   |
| 9  | `onState`          | state        | `on<State>`          | from ≠ to, state = to   |
| 10 | `onAfterTransition`| event or `*` | `onAfterTransition`  | always              |
| 11 | `onAfter`          | event or `*` | `onAfter<Event>`     | always              |
| 12 | `on`               | event        | `on<Event>`          | always              |

Hook ids camelize the target: event `open` → `onBeforeOpen`; state `closed`
→ `onLeaveClosed`. Families 3, 5 and 7 are wildcards by nature: their target
map lists the events they apply to (`"*"` matches any event, or an explicit
list).

> Ports adapt, they do not copy: the requirement is behavioural equivalence,
> not identical syntax (see `contracts/SUITE.md` § "Parity principle"). A
> port whose language has a different naming convention may map event/state
> names to hook ids with its own scheme, provided the same hook fires for
> the same event/state and name collisions resolve the same way. The TS
> camelize algorithm is the reference when a port chooses to mirror it.

**Init transition**: the machine's construction fires an implicit `init`
transition (from a pseudo-state to `spec.init`). Hooks whose event lists do
not include `init` never fire during construction — fixtures should list
explicit events, and runners must reset their hook log after construction
before asserting anything.

Each hook receives the lifecycle context `{ event, from, to, transition }`
(`event`/`transition` = the event being fired).

> Ground-truth note: in the TypeScript core the context's `event` field is
> overwritten while the queue runs and holds the **id of the hook currently
> executing** (e.g. `onBeforeOpen`), not the fired event name. Ports that
> keep `event` = the fired event name (this contract's wording) are
> intentional divergences; the fixtures do not assert this field.

**Halt**: when a hook returns the boolean `false`, the transition stops —
subsequent hooks do not run and `fire` returns `false`. If the halt happens
before the state-change step (6), the state is unchanged; after it, the
state has already changed (parity with the TypeScript core). Hooks returning
anything else (including `true`) let the transition continue.

## Fixture format

`spec/examples/*.json` holds machine fixtures:

```json
{
  "name": "lifecycle-order",
  "spec":   { "init": "...", "transitions": [...], "callbacks": {...}, "data": {...} },
  "expect": {
    "initialState": "closed",
    "data": { "author": "fsm" },
    "cases":   [ { "setup": [], "event": "open", "to": "opened" } ],
    "invalid": [ { "setup": [], "event": "close", "state": "closed" } ],
    "lifecycle": [
      { "setup": [], "event": "open",
        "order": ["onBeforeTransition", "onBeforeOpen", "onLeaveState",
                   "onLeaveClosed", "onTransition", "onEnterState",
                   "onEnterOpened", "onOpened", "onAfterTransition",
                   "onAfterOpen", "onOpen"] }
    ],
    "halted": [
      { "setup": [], "event": "open", "state": "closed",
        "veto": "onBeforeOpen",
        "notRun": ["onLeaveClosed", "onTransition", "onEnterOpened", "onOpen"] }
    ]
  }
}
```

- `cases` / `invalid` / `lifecycle` / `halted` each run on a **fresh
  machine**: fire every event in `setup` (all must succeed) first, then the
  asserted `event`;
- `lifecycle.order` lists the hook ids that must fire, in order. The runner
  registers a logging hook for every id mentioned (across all lifecycle
  entries of the fixture) and asserts the fired sequence equals `order`;
- `halted` additionally makes the hook named by `veto` return `false`, then
  asserts: `fire` returns `false`, the state equals `state`, and none of the
  `notRun` hooks fired;
- `data` asserts the key/value pairs are readable from the machine.

## How implementations consume this

1. Read every `spec/examples/*.json`;
2. Build the machine from the `spec` section (the API is
   implementation-specific — a constructor, a builder, a parser);
3. Assert each expectation, using a fresh machine per case.

The first reference implementation is `ts/` (`@ihelpee/fsm`); its contract
runner lives at `ts/test/contract.test.ts`. The TypeScript core drives the
lifecycle through instance methods (`onBeforeOpen` etc.), so its runner
translates the `callbacks` JSON into methods. Other languages may implement
`callbacks` natively.

## Out of contract scope (v2)

- **plugins** (history, visualize, guards-as-plugin): add-ons on top of the
  machine, TypeScript-specific. The guards plugin's veto/observe semantics
  are exactly the lifecycle halt mechanism, covered above;
- **async hooks / pending transitions**: the TypeScript core supports
  promise-returning observers; the contract is synchronous-only;
- **conditional destinations** (`to` as a function) and **`observe()`**
  (dynamic observer attachment): TypeScript API surface, not spec-driven.

## Adding a fixture

- Keep machines small and single-purpose (≤ 8 transitions);
- Name the file after the behaviour it proves (e.g. `lifecycle.json`);
- Include at least one `invalid` entry per fixture;
- Validate the fixture against the schema before committing.
