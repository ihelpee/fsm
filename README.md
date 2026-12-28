# fsm

One finite state machine specification, one core semantics, many ecosystems.

`fsm` is a multi-language finite state machine project. The **spec**
(in `spec/`) and the **contract tests** (in `contracts/`) are shared by every
language implementation, which each live in their own top-level folder:

| Folder    | Language       | Published as                     |
|-----------|----------------|----------------------------------|
| `ts/`     | TypeScript     | `@ihelpee/fsm` (npm)             |
| `go/`     | Go             | `github.com/ihelpee/fsm/go`      |
| `rust/`   | Rust           | `ihelpee-fsm` (crates.io)        |
| `python/` | Python         | `ihelpee-fsm` (PyPI)             |
| `ruby/`   | Ruby           | `ihelpee-fsm` (RubyGems)         |
| `rattle/` | Rattle         | TBD (no registry yet)            |
| `blood/`  | Blood          | TBD (no registry yet)            |

## Layout

```
fsm/
├── README.md
├── LICENSE
├── .gitignore
├── spec/        # the shared machine specification (JSON Schema + examples)
├── contracts/   # contract tests every implementation must pass
├── ts/          # TypeScript implementation → @ihelpee/fsm
├── go/          # Go implementation → github.com/ihelpee/fsm/go
├── rust/        # Rust implementation → ihelpee-fsm
├── python/      # Python implementation → ihelpee-fsm
├── ruby/        # Ruby implementation → ihelpee-fsm
├── rattle/      # Rattle implementation (placeholder, TBD registry)
└── blood/       # Blood implementation (placeholder, TBD registry)
```

## Rules of the road

- Each language lives entirely in its own folder; toolchain files
  (`go.mod`, `Cargo.toml`, `pyproject.toml`, `package.json`) belong there,
  never at the root.
- The root only holds cross-cutting files: docs, license, `spec/`,
  `contracts/`, CI.
- A CI check enforces the root allowlist: new files at the root fail the
  build until they are reviewed.

## Status

Pre-release. The TypeScript implementation is being ported from
[javascript-state-machine](https://github.com/ihelpee/javascript-state-machine),
which will be deprecated in favor of this project.
