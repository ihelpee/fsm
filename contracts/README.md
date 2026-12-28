# fsm contracts

Language-neutral contract tests. Every implementation must pass the same
behaviour, described once here and checked per-language.

## Format

`spec/examples/*.json` holds machine fixtures with two sections:

- `spec` — the machine description, valid against `spec/machine.schema.json`;
- `expect` — the behaviour the implementation must exhibit:
  - `initialState`;
  - `transitions`: each `{ event, from, to }` must fire from `from` and end
    in `to`;
  - `invalid`: each `{ event, from }` must be **rejected** (the machine must
    not change state).

## How implementations consume this

1. Read every `spec/examples/*.json`.
2. Build the machine from the `spec` section (the exact API is
   implementation-specific — a constructor, a builder, a parser).
3. Assert each expectation in order, using a fresh machine per fixture.

The first reference implementation is `ts/` (`@ihelpee/fsm`); the contract
runner for it lives at `ts/test/contract.test.ts`.

## Adding a fixture

- Keep machines small and single-purpose (≤ 8 transitions).
- Name the file after the behaviour it proves (e.g. `guards.json`).
- Include at least one `invalid` entry per fixture.
- Validate the fixture against the schema before committing:
  `npx ajv validate -s ../machine.schema.json -d <fixture>#/spec` (from any
  language tooling that has a JSON Schema validator).