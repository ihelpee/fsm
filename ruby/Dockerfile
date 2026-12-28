# fsm — Ruby (ihelpee-fsm)
# Run from the repo root:
#   docker build -f ruby/Dockerfile ruby/ .
FROM ruby:3.3-slim

WORKDIR /repo

COPY ruby/ ./ruby/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/ruby

CMD ["ruby", "-Ilib", "-Itest", "-e", "Dir['test/test_*.rb'].sort.each { |f| require File.expand_path(f) }"]