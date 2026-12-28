# fsm — PHP (ihelpee/fsm)
# Run from the repo root:
#   docker build -f php/Dockerfile php/ .
FROM php:8.3-cli

WORKDIR /repo

COPY php/ ./php/
COPY spec/ ./spec/
COPY contracts/ ./contracts/

WORKDIR /repo/php

# composer for the PHPUnit contract suite; tests/run.php is the fallback
RUN curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer && \
    composer install --no-interaction

CMD ["vendor/bin/phpunit"]