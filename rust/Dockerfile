# fsm — Rust (ihelpee-fsm)
# Run from the repo root:
#   docker build -f rust/Dockerfile rust/ .
FROM rust:1-slim

WORKDIR /repo

COPY rust/ ./rust/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/rust

CMD ["cargo", "test"]