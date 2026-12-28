# fsm — Kotlin (io.github.ihelpee:fsm)
# Run from the repo root:
#   docker build -f kotlin/Dockerfile kotlin/ .
FROM gradle:8.10-jdk21

WORKDIR /repo

COPY kotlin/ ./kotlin/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/kotlin

CMD ["gradle", "test", "--console=plain"]