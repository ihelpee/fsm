# fsm — TypeScript (@ihelpee/fsm)
# Run from the repo root:
#   docker build -f ts/Dockerfile ts/ .
# (build context must be the repo root so spec/ is available)
FROM node:20-slim

WORKDIR /repo

# the implementation and the shared spec/contracts live at the repo root
COPY ts/ ./ts/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/ts

RUN npm install --no-audit --no-fund

CMD ["npm", "test"]