# Canonical test suite

Every language implementation must pass the same suite of behaviour tests —
not only the contract fixtures, but the full breadth of the TypeScript core's
generic semantics. The TypeScript suite (`ts/test/`) is the origin; each
other language mirrors it as closely as its idiom allows.

## Parity principle: behaviour, not syntax

Ports must be **behaviourally equivalent** to the TypeScript core, not
syntactically identical. The FSM must execute CORRECTLY in every language;
the same surface syntax is not required.

- Where the core camelizes hook ids, a port may adapt to the language's own
  naming (underscores, kebab-case, case-insensitive maps, ...) as long as
  the observable behaviour is equivalent: the same hook fires for the same
  event/state, the same collisions resolve the same way.
- Where the language cannot express something (no closures-with-capture, no
  dynamic dispatch, no prototype chain), the port adapts: an alternative
  mechanism with equivalent observable semantics, or a documented
  exception in this file (never a silent skip).
- What MUST stay identical everywhere: transition resolution (state-specific
  beats wildcard), the 12-position lifecycle order, halt semantics (which
  positions leave the state unchanged, only strict `false` vetoes),
  invalid-transition errors without state change, no-op transitions,
  wildcards, and hook-exception propagation.

## Parity rules

The TS suite has three tiers:

1. **Portable (must exist in every language)** — behaviour driven by the
   specification, not by the TypeScript API:
   - construction: init state, custom data, methods;
   - wildcards: `from: '*'`, missing `from`, `to: '*'` (no-op),
     no-op with multiple `from`s, unknown destination states;
   - transitions: multiple `from`s per event, same-name transitions across
     states, no-op transitions (from == to) skip enter/leave lifecycle;
   - lifecycle: the full hook order (contract v2), cancelable hooks (halt),
     hooks for multi-`from`/`to` transitions, custom init transition hooks;
   - introspection: `is`, `can`/`cannot`, `allStates`, `allTransitions`,
     `transitions`;
   - errors: invalid transition raises and leaves state unchanged;
     exceptions in hooks are not swallowed;
   - data: mixed into the machine;
   - camelization: event/hook names with dashes or underscores;
   - issues: #12 (return values), #17 (exceptions propagate), #19 (context),
     #64 (double wildcard does not change state);
   - security: reserved transition names rejected (where the language has
     the concept); prototype-pollution guards are JavaScript-specific and
     skipped elsewhere.

2. **Language-idiomatic (adapt, don't copy)** — the same intent expressed
   with the language's own conventions: factory/apply become builder
   functions or composition; `goto` becomes a documented escape hatch or is
   skipped when the language has no dynamic dispatch.

3. **TypeScript-only (skipped elsewhere, documented here)** — features with
   no cross-language equivalent in the spec: `defineMachine` (typed API),
   plugins (history, visualize, guards-as-plugin), `observe()` dynamic
   observer attachment, async/promise lifecycle (the contract is
   synchronous), JS prototype-pollution specifics.

## Where the suites live

| Language | Suite                              | Runner command (in Docker)        |
|----------|------------------------------------|-----------------------------------|
| ts       | `ts/test/` (origin, 163 tests)     | `npm test`                        |
| go       | `go/fsm_test.go` + `go/suite_test.go` | `go test ./...`                |
| rust     | `rust/tests/contract.rs` + `rust/tests/suite.rs` | `cargo test`     |
| python   | `python/tests/test_contract.py` + `python/tests/test_suite.py` | `pytest` |
| ruby     | `ruby/test/test_contract.rb` + `ruby/test/test_suite.rb` | `ruby` |
| php      | `php/tests/ContractTest.php` + `php/tests/SuiteTest.php` | `phpunit`  |
| kotlin   | `kotlin/src/test/kotlin/.../ContractTest.kt` + `SuiteTest.kt` | `gradle test` |
| swift    | `swift/Tests/IhelpeeFsmTests/`     | `swift test`                      |

Every suite file must:

- load the same fixtures from `spec/examples/` (the contract runner does
  this already);
- add the portable tests from tier 1 above, written idiomatically;
- run in the language's Docker image (no local toolchains).

## Adding a behaviour test

1. Write it first in `ts/test/` (the origin suite);
2. Port it to every other language in the same change;
3. If a behaviour cannot be expressed in a language, document the exception
   in this file rather than skipping silently.<!-- trigger release cycle test -->
