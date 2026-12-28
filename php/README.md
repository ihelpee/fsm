# fsm (PHP)

A tiny, dependency-free finite state machine for PHP 8.1+, driven by a
declarative spec array. Part of the [fsm](https://github.com/ihelpee/fsm)
multi-language project: it reads the language-neutral contract
(`contracts/README.md`, v2) and passes the shared behavior tests.

```php
use Ihelpee\Fsm\Machine;

$machine = new Machine([
    'init' => 'green',
    'transitions' => [
        ['name' => 'warn',  'from' => 'green',         'to' => 'yellow'],
        ['name' => 'panic', 'from' => ['green', 'yellow'], 'to' => 'red'],
        ['name' => 'clear', 'from' => ['red', 'yellow'],   'to' => 'green'],
    ],
]);

$machine->state;          // 'green'
$machine->is('green');    // true
$machine->can('warn');    // true
$machine->fire('warn');   // true — state is now 'yellow'
$machine->can('panic');   // true
```

## Installation

```sh
composer require ihelpee/fsm
```

> Note: the package is not published on Packagist yet. Until then, install it
> from a VCS repository or path repository in your `composer.json`.

Requires PHP >= 8.1. No runtime dependencies.

## Quick start

The traffic light above is the whole story:

```php
$machine = new Machine([
    'init' => 'green',
    'transitions' => [
        ['name' => 'warn',  'from' => 'green',            'to' => 'yellow'],
        ['name' => 'panic', 'from' => ['green', 'yellow'], 'to' => 'red'],
        ['name' => 'clear', 'from' => ['red', 'yellow'],   'to' => 'green'],
    ],
]);

$machine->fire('warn');   // true, now in 'yellow'
$machine->is('yellow');   // true
$machine->can('panic');   // true
$machine->cannot('warn'); // true — 'warn' is only declared from 'green'
```

## Transitions

Each transition is `['name' => ..., 'from' => ..., 'to' => ...]`:

- **`from`** accepts a single state or a list of states:

  ```php
  ['name' => 'panic', 'from' => ['green', 'yellow'], 'to' => 'red'],
  ```

- **wildcard source**: `'from' => '*'` — or omitting `from` entirely — allows
  the event from any state:

  ```php
  ['name' => 'stop', 'from' => '*', 'to' => 'stopped'],
  ['name' => 'stop', 'to' => 'stopped'], // same thing
  ```

- **no-op destination**: `'to' => '*'` — or omitting `to` — keeps the machine
  in its current state. The lifecycle still runs with `from == to`, so no
  leave/enter hooks fire:

  ```php
  ['name' => 'noop', 'from' => '*'], // pure no-op from any state
  ```

- the same event name may be declared from several states with different
  destinations (`eat` from `hungry` → `satisfied`, from `satisfied` → `full`,
  from `full` → `sick`); resolution picks the state-specific mapping, falling
  back to the wildcard.

## Introspection

- **`state`** — public property, the current state;
- **`is(string|array $target)`** — true when the current state equals the
  target, or is contained in the list;
- **`can(string $event)` / `cannot(string $event)`** — whether the event is
  available from the current state (never throws, even for unknown events);
- **`transitions()`** — events available from the current state, sorted;
- **`allStates()` / `allTransitions()`** — every state / every event declared
  in the spec, sorted.

```php
$machine->is(['green', 'red']); // true when in green or red
$machine->transitions();        // e.g. ['clear', 'panic'] from 'yellow'
$machine->allStates();          // ['green', 'red', 'yellow', ...], sorted
$machine->allTransitions();     // every declared event, sorted
```

## fire()

`fire(string $event): bool` runs the event through the full lifecycle:

- **`true`** — the transition ran (or was a no-op) successfully;
- **`false`** — a lifecycle hook vetoed it by returning `false` (see
  [Lifecycle](#lifecycle));
- **throws `Ihelpee\Fsm\InvalidTransition`** when the event is not available
  from the current state — the state is left unchanged and the machine stays
  usable:

```php
use Ihelpee\Fsm\InvalidTransition;

try {
    $machine->fire('panic'); // not available from 'green'
} catch (InvalidTransition $e) {
    $e->event;     // 'panic'
    $e->fromState; // 'green'
    $e->getMessage(); // 'transition is invalid in current state: panic from green'
}
```

## Lifecycle

Every `fire()` runs a fixed queue of up to 12 lifecycle hooks (contract v2).
Hooks are registered in the spec via `callbacks`, shaped as
`family => target => event-or-list`, and a hook only fires when the event
being fired is listed under its target (`'*'` matches any event). For the
event `open` transitioning `closed → opened`, the queue is:

| #  | family              | fires when             |
|----|---------------------|------------------------|
| 1  | `onBeforeTransition`| always                 |
| 2  | `onBefore<Event>`   | always                 |
| 3  | `onLeaveState`      | from ≠ to              |
| 4  | `onLeave<From>`     | from ≠ to              |
| 5  | `onTransition`      | always                 |
| 6  | — state change —    | from ≠ to              |
| 7  | `onEnterState`      | from ≠ to              |
| 8  | `onEnter<To>`       | from ≠ to              |
| 9  | `on<To>`            | from ≠ to              |
| 10 | `onAfterTransition` | always                 |
| 11 | `onAfter<Event>`    | always                 |
| 12 | `on<Event>`         | always                 |

No-op transitions (`from == to`) skip positions 3–4 and 7–9, but still run
the rest.

```php
$machine = new Machine([
    'init' => 'closed',
    'transitions' => [
        ['name' => 'open', 'from' => 'closed', 'to' => 'opened'],
    ],
    'callbacks' => [
        'onBefore' => ['*' => ['open']],
        'onEnter'  => ['opened' => ['open']],
        'on'       => ['*' => ['open']],
    ],
]);
```

### Halt

A hook can **veto** the transition by returning the boolean `false` — `fire()`
then returns `false` and the remaining hooks do not run:

- a halt **before** the state-change step (position 6) leaves the state
  unchanged;
- a halt **after** it means the state has already changed (parity with the
  TypeScript core).

```php
$machine->observe('onBeforeOpen', fn (array $ctx): bool => $ctx['from'] !== 'closed');
$machine->fire('open'); // false — vetoed before the state change
$machine->is('closed'); // true
```

### Hook context

Every hook receives the lifecycle context array:

```php
['event' => 'open', 'from' => 'closed', 'to' => 'opened', 'transition' => 'open']
```

(`from` is `null` only for the implicit `init` transition fired at
construction.)

## data

The `data` key of the spec is copied into a public, read/write property:

```php
$machine = new Machine([
    'init' => 'closed',
    'transitions' => [['name' => 'open', 'from' => 'closed', 'to' => 'opened']],
    'data' => ['author' => 'fsm', 'version' => 2],
]);

$machine->data['author'];  // 'fsm'
$machine->data['version']; // 2
```

When no `data` is declared, `$machine->data` is `[]`.

## observe()

`observe(string $hookId, callable $hook)` registers a hook by its generated
id — handy for logging and vetoing without touching the spec. Hook ids are
camelized: event `open` → `onBeforeOpen`, state `closed` → `onLeaveClosed`.
Dashes and underscores camelize like the TypeScript core: event
`do-with-dash` → `onBeforeDoWithDash`, state `has_underscore` →
`onEnterHasUnderscore`.

```php
$log = [];
$machine->observe('onBeforeOpen', static function (array $ctx) use (&$log): void {
    $log[] = $ctx;
});
$machine->fire('open');
// $log: [['event' => 'open', 'from' => 'closed', 'to' => 'opened', 'transition' => 'open']]
```

Multiple observers may share a hook id; they run in registration order. The
construction fires the implicit `init` transition (or the custom one below),
so hooks attached afterwards only see later events.

## Custom init

`init` may also be an object — `{ name, from, to }` — which fires as a real,
named transition at construction (the full lifecycle runs):

```php
$machine = new Machine([
    'init' => ['name' => 'boot', 'from' => 'booting', 'to' => 'complete'],
    'transitions' => [],
]);

$machine->state;           // 'complete'
$machine->allStates();     // ['booting', 'complete']
$machine->allTransitions(); // ['boot']
```

A missing, empty or malformed `init` (or an object init without `name`,
`from` and `to`) throws `InvalidArgumentException`.

## Exceptions

- `Ihelpee\Fsm\InvalidTransition` (extends `RuntimeException`) — fired an
  event unavailable from the current state; carries `->event` and
  `->fromState`; the state is unchanged.
- `InvalidArgumentException` — invalid spec: missing/empty `init`, missing
  custom init fields, empty `from` list, empty hook id in `observe()`.

Exceptions thrown inside hooks are **not** swallowed — they propagate out of
`fire()`.

## Tests

```sh
composer install
vendor/bin/phpunit
```

No PHPUnit? There is a dependency-free fallback runner:

```sh
php tests/run.php
```

Or via Docker, from the repository root:

```sh
docker compose -f php/docker-compose.yml up --build --abort-on-container-exit
```

## Part of fsm

This package is the PHP implementation of [fsm](https://github.com/ihelpee/fsm),
a multi-language finite state machine project with a shared, language-neutral
contract and behavior test suite.

## License

Apache-2.0. See [LICENSE](../LICENSE).