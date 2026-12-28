# blood (placeholder)

Placeholder for a Blood implementation of the fsm state machine.

Blood ([anomalyco/blood](https://github.com/anomalyco/blood), from Anomaly —
the OpenCode team) is a general-purpose language that compiles to native code
and WebAssembly, with incremental checking, property-based testing and
compile-time ownership.

It is **early pre-alpha** ("will change a lot, with no backward compatibility
before 1.0") and has no central package registry yet — packages live in the
repository itself (`pkg/`).

When Blood stabilizes, this folder will hold the fsm implementation in
Blood, reading the language-neutral specification in `spec/` and passing the
contract tests in `contracts/`. Toolchain: `blood new` / `blood test` /
`blood run`.

For now this is a stub only — do not depend on it.