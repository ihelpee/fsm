# fsm contracts

Language-neutral contract tests. Every implementation must pass the same
behaviour, described once here and checked per-language.

## Contract v1 — semantics

An implementation reads a machine `spec` (see `spec/machine.schema.json`) and
exposes, in its own idiom:

- **state** — the current state (starts at `spec.init`);
- **can(event)** — true when `event` is available from the current state.
  A state-specific mapping wins; otherwise the wildcard `*` mapping is used.
  Unknown events are never available. Note: an event declared for *another*
  state is still "available" here — availability is per-event-name, and the
  rejection happens at fire time (see below);
- **cannot(event)** — the negation of `can`;
- **fire(event)** — when `can(event)` is true, moves to the transition's `to`
  state and returns true; when the event is unavailable, fire **raises an
  error** (the state must not change);
- **transitions()** — the events available from the current state
  (state-specific plus wildcard). The runner compares them as a sorted set.

Optional spec sections (`callbacks`, `data`, …) must be accepted and ignored
by the contract runner; lifecycle behaviour is out of contract v1 scope.

## Fixture format

`spec/examples/*.json` holds machine fixtures:

```json
{
  "name": "traffic-light",
  "spec":   { "init": "...", "transitions": [ ... ] },
  "expect": {
    "initialState": "green",
    "cases":   [ { "setup": ["warn"], "event": "panic", "to": "red" } ],
    "invalid": [ { "setup": [], "event": "panic", "state": "green" } ]
  }
}
```

Each case runs on a **fresh machine**: fire every event in `setup` (all must
succeed), then the asserted `event`, then check `state`. Invalid entries
assert `can` is false, `fire` raises, and the state is unchanged.

## How implementations consume this

1. Read every `spec/examples/*.json`;
2. Build the machine from the `spec` section (the API is
   implementation-specific — a constructor, a builder, a parser);
3. Assert each expectation, using a fresh machine per case.

The first reference implementation is `ts/` (`@ihelpee/fsm`); its contract
runner lives at `ts/test/contract.test.ts`.

## Adding a fixture

- Keep machines small and single-purpose (≤ 8 transitions);
- Name the file after the behaviour it proves (e.g. `guards.json`);
- Include at least one `invalid` entry per fixture;
- Validate the fixture against the schema before committing.