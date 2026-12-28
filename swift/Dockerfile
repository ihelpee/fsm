# fsm — Swift (IhelpeeFsm)
# Run from the repo root:
#   docker build -f swift/Dockerfile swift/ .
FROM swift:6.0

WORKDIR /repo

COPY swift/ ./swift/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/swift

CMD ["swift", "test"]