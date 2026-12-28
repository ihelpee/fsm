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
| `php/`    | PHP            | `ihelpee/fsm` (Packagist)        |
| `kotlin/` | Kotlin         | `io.github.ihelpee:fsm` (Maven)  |
| `swift/`  | Swift          | Swift Package (`IhelpeeFsm`)     |
| `rattle/` | Rattle         | TBD (no registry yet)            |
| `blood/`  | Blood          | TBD (pre-alpha, no registry)     |

## Layout

```
fsm/
├── README.md
├── LICENSE              # Apache-2.0
├── .gitignore
├── spec/                # the shared machine specification (JSON Schema + examples)
├── contracts/           # contract tests every implementation must pass
├── ts/                  # TypeScript implementation → @ihelpee/fsm
├── go/                  # Go implementation → github.com/ihelpee/fsm/go
├── rust/                # Rust implementation → ihelpee-fsm
├── python/              # Python implementation → ihelpee-fsm
├── ruby/                # Ruby implementation → ihelpee-fsm
├── php/                 # PHP implementation → ihelpee/fsm
├── kotlin/              # Kotlin implementation → io.github.ihelpee:fsm
├── swift/               # Swift implementation → IhelpeeFsm
├── rattle/              # Rattle implementation (placeholder)
└── blood/               # Blood implementation (placeholder)
```

## Running the tests

Each language has a `Dockerfile` and a `docker-compose.yml` that runs its
tests in isolation, with no toolchain installed on your machine:

```sh
docker compose -f ts/docker-compose.yml up --build --abort-on-container-exit
docker compose -f go/docker-compose.yml up --build --abort-on-container-exit
# ... one per language
```

The Docker build context is the **repo root**, so every image sees `spec/`
and `contracts/` next to the implementation.

## Rules of the road

- Each language lives entirely in its own folder; toolchain files
  (`go.mod`, `Cargo.toml`, `pyproject.toml`, `package.json`, …) belong
  there, never at the root.
- The root only holds cross-cutting files: docs, license, `spec/`,
  `contracts/`, CI.
- A CI check enforces the root allowlist: new files at the root fail the
  build until they are reviewed.

## Status

Pre-release. The TypeScript implementation is being ported from
[javascript-state-machine](https://github.com/ihelpee/javascript-state-machine),
which will be deprecated in favor of this project.

## License

Apache-2.0. See [LICENSE](LICENSE).