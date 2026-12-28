# FSM — Finite State Machine

One finite state machine specification, one core semantics, many ecosystems.

An [ihelpee](https://ihelpee.com) open-source project.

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
| `rattle/` | Rattle         | N/A (research preview, no registry) |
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
├── rattle/              # Rattle implementation (Rust dialect)
└── blood/               # Blood implementation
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

## Test parity

Every language runs the same behaviour suite, not just the contract
fixtures. The TypeScript suite (`ts/test/`) is the origin; the portability
tiers and the per-language locations are documented in
[contracts/SUITE.md](contracts/SUITE.md). The behaviour contract itself is
in [contracts/README.md](contracts/README.md).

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

## About ihelpee

`fsm` is authored and maintained by
**[Alex Gotardi](https://github.com/alexgotardi)** — AI & Distributed
Systems Architect — and by [Ihelpee Tecnologia](https://ihelpee.com), a
technology company in São Paulo, Brazil, with more than 10 years of
existence and 20+ years of experience in technology. Ihelpee brings
applied intelligence to companies: implanting AI into processes,
supporting decisions, and training teams with clear limits and
owner-approvals — including the [Prumo](https://ihelpee.com/prumo/)
method for AI-assisted software development.

Alex on [LinkedIn](https://www.linkedin.com/in/alexgotardi) ·
GitHub [@alexgotardi](https://github.com/alexgotardi).

## Contributing

Contributions must be licensed under Apache-2.0, and "ihelpee" is a
registered trademark of Ihelpee Tecnologia Ltda. — see
[CONTRIBUTING.md](CONTRIBUTING.md) for the full terms.

## Releases

All implementations share one version. A release is tagged once at the
repository root (`v0.2.0`, `v0.3.0`, …); each package's version field is
bumped in the same commit, so every registry publishes the same number.
If a language later needs an out-of-band release, it gets its own tag
(`ts/v0.2.1`, `go/v0.2.1`, …) while the shared spec/contract stays at the
monorepo version.

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

---

<a href="https://ihelpee.com"><img src=".assets/logo-ihelpee.svg" alt="ihelpee" width="32"></a> <a href="https://ihelpee.com">ihelpee</a> — Applied Intelligence