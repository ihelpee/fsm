# fsm — Python (ihelpee-fsm)
# Run from the repo root:
#   docker build -f python/Dockerfile .
FROM python:3.12-slim

WORKDIR /repo

COPY README.md ./README.md
COPY python/ ./python/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/python

RUN pip install --no-cache-dir pytest .

CMD ["pytest", "tests/", "-q"]