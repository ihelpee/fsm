# fsm — Blood (github.com/anomalyco/blood)
# Run from the repo root:
#   docker build -f blood/Dockerfile blood/ .
#
# The official installer (tools/install/install.sh) picks the linux-arm64
# archive when the release has one; Blood needs Clang 16+ to compile.
FROM ubuntu:24.04

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        clang \
        curl \
        tar \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://raw.githubusercontent.com/anomalyco/blood/HEAD/tools/install/install.sh -o /tmp/install.sh \
    && sh /tmp/install.sh --version 0.0.25 \
    && rm /tmp/install.sh

ENV PATH="/root/.blood/bin:${PATH}"

WORKDIR /repo

COPY blood/ ./blood/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/blood

CMD ["blood", "test"]