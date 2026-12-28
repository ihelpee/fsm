# blood — the fsm state machine in Blood

A real implementation of the fsm contract v2 (`contracts/README.md`) in
[Blood](https://github.com/anomalyco/blood) (Anomaly — the OpenCode team):
a general-purpose language that compiles to native code and WebAssembly,
with incremental checking, property-based testing and compile-time
ownership.

It is **early pre-alpha** ("will change a lot, with no backward
compatibility before 1.0") and has no central package registry yet —
packages live in the repository itself (`pkg/`). This folder is a single
Blood package (`package.blood`, namespace `blood`).

## What is implemented

- **Core v1**: `state` (starts at `spec.init`), `is`, `can`/`cannot`
  (state-specific mapping wins, then the wildcard `*`; unknown events are
  never available), `fire` (raises `InvalidTransition` and leaves the
  state unchanged when no mapping exists), `transitions`/`allStates`/
  `allTransitions` (sorted), and `data` (the key/value pairs of
  `spec.data`, readable from the machine).
- **Lifecycle v2**: the fixed 12-slot queue of `contracts/README.md`
  (families `onBeforeTransition` … `on`), hook ids camelize the target
  (`open` → `onBeforeOpen`, `closed` → `onLeaveClosed`), the implicit
  `init` transition fired at construction, and **halt**: a hook
  returning `false` stops the transition (`fire` returns `false`; the
  state is unchanged when the halt happens before the state-change step
  and already changed after it — parity with the TypeScript core).
- **Spec reader**: `spec.blood` parses the machine spec JSON
  (`spec/machine.schema.json` shape: `init`, `transitions` with
  `from`/`to` as string, list or wildcard, `callbacks`, `data`) via
  `std.json`.
- **Contract runner**: `contract.blood` reads every fixture in
  `spec/examples/` and asserts the expectations (initial state, data,
  cases, invalid, lifecycle order, halted).

## Layout

| File                | Role                                          |
|---------------------|-----------------------------------------------|
| `package.blood`     | the package manifest (namespace `blood`)      |
| `fsm.blood`         | the engine: `Machine`, queue, halt, camelize  |
| `spec.blood`        | the spec JSON reader                          |
| `contract.blood`    | the contract v2 fixture runner                |
| `contract_tests.blood` | the fixture tests (one per fixture section) |
| `suite_tests.blood` | the portable tier-1 suite of `contracts/SUITE.md` |
| `Dockerfile`        | the test image (Blood v0.0.25 + Clang 16+)    |
| `docker-compose.yml`| runs `blood test` with the repo root as context |

## Running the tests

Never install the toolchain on the host — everything runs in Docker
(linux/arm64; the official installer ships a `linux-arm64` archive):

```sh
docker compose -f blood/docker-compose.yml up --build --abort-on-container-exit
```

The Docker build context is the **repo root**, so the image sees
`spec/examples/` next to the implementation. The container runs
`blood test`, which executes the contract fixtures and the portable
suite (43 tests).

## Notes

- Blood has no `let mut` (locals are mutable until borrowed) and no
  `if let` (use `is`); the engine follows those rules.
- Hooks are registered by id with their family position and event list;
  the queue is rebuilt per fire from the registered hooks, so a hook
  that vetoes simply stops the walk.
- The TypeScript core (`ts/`) is the origin of the semantics; this
  implementation mirrors its observable behaviour (including the
  per-state `can` resolution and the halt-after-state-change parity).