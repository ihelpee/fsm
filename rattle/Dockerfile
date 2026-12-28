# fsm — Rattle (anthropics/rattle, Rust dialect)
#
# The community image ships a prebuilt compiler (the rattleup build of
# anthropics/rattle 3237c1496, x86-64 Linux); no toolchain is installed on
# the host. On Apple Silicon / arm64 hosts Docker emulates amd64, which
# works but is slow — the GitHub Actions job runs the same tests on a
# native x86-64 runner.
#
# Run from the repo root:
#   docker build -f rattle/Dockerfile rattle/ .
FROM --platform=linux/amd64 ghcr.io/nwnuyhs/rattle:slim

WORKDIR /repo

COPY rattle/ ./rattle/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

# Build the test runner once (unproved build, per the Rust dialect's
# starting point; proofs are out of scope for this implementation).
RUN rattle-run --build-only --release -o run_tests rattle

# CMD runs the contract fixtures + the portable tier-1 suite, then verifies
# that hook exceptions propagate: the child mode (`--hook-panic`) must abort
# with a non-zero exit code and the panic message on stderr.
CMD ["bash", "-c", "./run_tests spec/examples; code=$?; if [ $code -ne 0 ]; then exit $code; fi; ./run_tests spec/examples --hook-panic > /dev/null 2> /tmp/panic.err; code=$?; if [ $code -eq 0 ]; then echo 'FAIL: hook-panic child did not abort'; exit 1; fi; grep -q 'hook boom' /tmp/panic.err || { echo 'FAIL: hook-panic child lost the panic message'; exit 1; }; echo 'hook exception propagated OK'"]