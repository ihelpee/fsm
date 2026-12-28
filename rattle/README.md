# rattle — fsm in Rattle

A real implementation of the fsm state machine in
[Rattle](https://github.com/anthropics/rattle) — Anthropic's verified,
Rust-like language (research preview). It reads the language-neutral
specification in `spec/` and passes the contract tests in `contracts/`.

> The previous placeholder here pointed at the wrong repository
> (`vunokfertoas/rattle`, an unrelated stub). The language is
> `anthropics/rattle`; see its `skills/rattle/SKILL.md`,
> `rattle/docs/GUIDE.md` and `rattle/docs/REFERENCE.md`.

## What is implemented

Contract **v2** (`contracts/README.md`), in the **Rust dialect**
(`.rs` files — the easiest starting point; panics on overflow/OOB are
allowed, proofs are skipped):

- **core** — `state`, `is`, `can`/`cannot`, `fire` (raises on an invalid
  transition, state unchanged), `transitions()`/`allStates()`/
  `allTransitions()` (sorted), `data` (the `spec.data` key/value pairs);
- **lifecycle** — the fixed 12-position hook queue of the TypeScript
  core (`onBeforeTransition` … `on`), halt on a hook returning `false`,
  the implicit `init` transition at construction, camelized hook ids
  (`open` → `onBeforeOpen`, `SECOND_STATE` → `onEnterSecondState`);
- **spec parsing** — a small JSON parser (`src/json.rs`), because the
  Rattle standard library has no JSON module; fixtures are loaded from
  `spec/examples/` at run time.

Semantics mirror the TypeScript core (`ts/src/jsm.ts`) and the Go port
(`go/fsm.go`), including the wildcard rules (`from: '*'` / missing
`from`, `to: '*'` / missing `to` as no-op) and the pseudo-state `"none"`.

## Layout

```
rattle/
├── src/
│   ├── json.rs     # minimal JSON parser (objects keep file order)
│   ├── machine.rs  # the fsm engine (core + lifecycle v2)
│   └── main.rs     # contract runner + portable tier-1 suite
├── Dockerfile      # prebuilt community compiler image, amd64
├── docker-compose.yml
└── README.md
```

The test runner is a single binary: `run_tests <examples-dir>` loads
every fixture, asserts every expectation with a fresh machine per case,
then runs the portable tier-1 tests from `contracts/SUITE.md`. It exits
with the number of failures.

## How to run

The toolchain is a **prebuilt community image** (the rattleup build of
`anthropics/rattle` 3237c1496, x86-64 Linux); no toolchain is installed
on the host:

```sh
docker compose -f rattle/docker-compose.yml up --build --abort-on-container-exit
```

The image is `linux/amd64`. On Apple Silicon / arm64 hosts Docker
emulates it — it works, but compilation is slow (minutes). The CI job
(`.github/workflows/ci.yml`, job `rattle`) runs the same tests on a
native x86-64 runner, using the community container directly:

```sh
# on an x86-64 Linux host or CI runner
rattle-run --build-only --release -o run_tests rattle
./run_tests spec/examples
```

Hook exceptions are not swallowed (parity with the TS core, issue #17),
but Rattle panics abort the whole process and the standard library has
no subprocess API, so the propagation test runs the engine in a child
mode (`./run_tests spec/examples --hook-panic`), which must abort with
a non-zero exit code and `hook boom` on stderr — the Dockerfile CMD and
the CI job both verify that.

## Status and limits

- The build is **unproved** (`rattle-run --unproved`, the default): the
  Rust dialect gets ordinary safety verdicts but no theorems; proving
  the engine with AnTT contracts is future work (the skill's loop:
  `specs/`, `proofs/`, `bazel build`).
- The suite covers the contract fixtures plus the portable tier-1
  behaviours from `contracts/SUITE.md` (construction, wildcards,
  transitions, lifecycle, introspection, errors, data, camelization).
  Language-idiomatic and TypeScript-only tiers are out of scope here,
  as documented in `contracts/SUITE.md`.
- Rattle has no JSON module and no `Command`/subprocess API in its
  standard library; both gaps are worked around (`src/json.rs`, child
  mode above).