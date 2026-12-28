# fsm — Go (github.com/ihelpee/fsm/go)
# Run from the repo root:
#   docker build -f go/Dockerfile go/ .
FROM golang:1.22-alpine

WORKDIR /repo

COPY go/ ./go/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/go

CMD ["go", "test", "./..."]