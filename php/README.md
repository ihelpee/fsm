# ihelpee/fsm (PHP)

PHP implementation of the [fsm](https://github.com/ihelpee/fsm) state machine.

Published as [`ihelpee/fsm`](https://packagist.org/packages/ihelpee/fsm) on
Packagist.

Placeholder for now; the real engine is being ported from the TypeScript core
(`ts/`). Reads the language-neutral specification in `spec/` and must pass the
contract tests in `contracts/`.

## Development

```sh
composer install
composer test
# or, without PHPUnit:
php tests/run.php
```