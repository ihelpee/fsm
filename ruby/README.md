# ihelpee-fsm

Ruby implementation of the [fsm](https://github.com/ihelpee/fsm) finite state
machine. Build a machine from a plain spec hash, fire named events, and hook
into a fixed lifecycle queue — with the exact semantics of the shared
[contract v2](../contracts/README.md).

```ruby
require 'ihelpee_fsm'

machine = IhelpeeFsm::Machine.new(
  'init' => 'green',
  'transitions' => [
    { 'name' => 'warn',  'from' => 'green',  'to' => 'yellow' },
    { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
    { 'name' => 'clear', 'from' => %w[red yellow], 'to' => 'green' }
  ]
)

machine.state     # => 'green'
machine.fire('warn')   # => true
machine.can?('panic')  # => true
machine.can?('clear')  # => true
```

## Installation

Add to your Gemfile:

```ruby
gem 'ihelpee-fsm'
```

Or install directly:

```sh
gem install ihelpee-fsm
```

> Note: the gem is not published to RubyGems yet — the `Gemfile` line above is
> the planned release path. Until then, vendor the gem with
> `gem 'ihelpee-fsm', path: 'ruby'` from the repository root, or add `lib/` to
> your load path.

## Quick start

A classic traffic light:

```ruby
require 'ihelpee_fsm'

machine = IhelpeeFsm::Machine.new(
  'init' => 'green',
  'transitions' => [
    { 'name' => 'warn',  'from' => 'green',  'to' => 'yellow' },
    { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
    { 'name' => 'calm',  'from' => 'red',    'to' => 'yellow' },
    { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' }
  ]
)

machine.state          # => 'green'
machine.fire('warn')   # => true
machine.state          # => 'yellow'
machine.can?('panic')  # => true
machine.can?('warn')   # => false — 'warn' is only declared from 'green'
```

Check where you are and what comes next:

```ruby
machine.is('yellow')        # => true
machine.is(%w[green red])   # => false
machine.transitions         # => ["clear", "panic"] — events available now, sorted
machine.fire('panic')       # => true, machine is now in 'red'
machine.fire('calm')        # => true, back to 'yellow'
```

## Transitions

Each transition has a `name` (the event), an optional `from` (a state, a list
of states, or the wildcard `'*'`) and an optional `to`.

### `from` as a string, a list, or a wildcard

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => 'stopped',
  'transitions' => [
    { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
    { 'name' => 'start',   'from' => %w[ready paused], 'to' => 'running' },
    { 'name' => 'pause',   'from' => 'running', 'to' => 'paused' },
    { 'name' => 'stop',    'from' => '*', 'to' => 'stopped' }
  ]
)

machine.fire('prepare')  # stopped -> ready
machine.fire('stop')     # wildcard from: any state can go to 'stopped'
machine.state            # => 'stopped'
```

A missing `from` is the same as `'*'` — the transition applies from every
state:

```ruby
{ 'name' => 'stop', 'to' => 'stopped' }  # same as 'from' => '*'
```

### No-op transitions: `to` missing or `'*'`

A transition without a `to` (or with `to: '*'`) is a **no-op**: the event is
available, but the state stays put. Useful for side-effect events:

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => 'A',
  'transitions' => [
    { 'name' => 'step', 'from' => 'A', 'to' => 'B' },
    { 'name' => 'ping', 'from' => '*' }          # missing to => no-op
  ]
)

machine.can?('ping')   # => true
machine.fire('ping')   # => true
machine.state          # => 'A' — unchanged
```

## Queries: `can?`, `cannot?`, `is`

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => 'green',
  'transitions' => [
    { 'name' => 'warn',  'from' => 'green',  'to' => 'yellow' },
    { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' }
  ]
)

machine.can?('warn')     # => true
machine.can?('panic')    # => false
machine.cannot?('panic') # => true

# unknown events never crash a query
machine.can?('jibber')   # => false

machine.is('green')             # => true
machine.is(%w[green yellow])    # => true — a list matches membership
```

## Firing: `fire`

`fire(event)` returns `true` on success and **raises
`IhelpeeFsm::InvalidTransition`** when the event is unavailable in the
current state — the state never changes on an invalid fire:

```ruby
begin
  machine.fire('panic')  # not available from 'green'
rescue IhelpeeFsm::InvalidTransition => e
  e.event       # => 'panic'
  e.from_state  # => 'green'
end

machine.state  # => 'green'
```

`fire` returns `false` — it does not raise — when a lifecycle hook vetoes the
transition (see [Lifecycle](#lifecycle)).

## Lifecycle

Firing an event runs a **fixed queue of 12 hooks** (contract v2), with the
state changing in the middle of the queue — exactly like the TypeScript core:

| #  | Hook id            | Fires when                          |
|----|--------------------|-------------------------------------|
| 1  | `onBeforeTransition` | always                            |
| 2  | `onBefore<Event>`  | always                              |
| 3  | `onLeaveState`     | state changes (from ≠ to)           |
| 4  | `onLeave<State>`   | state changes, state = from         |
| 5  | `onTransition`     | always                              |
| 6  | — state change —   | state changes                       |
| 7  | `onEnterState`     | state changes                       |
| 8  | `onEnter<State>`   | state changes, state = to           |
| 9  | `on<State>`        | state changes, state = to           |
| 10 | `onAfterTransition` | always                             |
| 11 | `onAfter<Event>`   | always                              |
| 12 | `on<Event>`        | always                              |

Register hooks via the `callbacks` section of the spec:

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => 'closed',
  'transitions' => [{ 'name' => 'open', 'from' => 'closed', 'to' => 'opened' }],
  'callbacks' => {
    'onBefore' => { 'open' => 'open' },
    'onEnter'  => { 'opened' => 'open' },
    'on'       => { 'open' => 'open' }
  }
)
```

Hook ids camelize the target: event `open` → `onBeforeOpen`, state `opened` →
`onEnterOpened`. No-op transitions (from == to) skip steps 3, 4, 7, 8 and 9 —
they only run the "always" hooks.

### Halt

Any hook that returns `false` **halts** the transition: subsequent hooks do
not run and `fire` returns `false`. If the halt happens before the state
change (step 6) the state is unchanged; after it, the state has already
changed. Hooks returning anything else (including `true`) let the transition
continue.

```ruby
machine.observe('onBeforeOpen', ->(ctx) { false })
machine.fire('open')  # => false — vetoed; state stays 'closed'
```

Each hook receives the context hash `{ 'event' => ..., 'from' => ..., 'to' => ..., 'transition' => ... }`.

## `observe`

For hooks registered at runtime (e.g. logging), use `observe` with the
camelized hook id. Note that hooks attached after construction do **not** see
the construction-time init transition:

```ruby
fired = []
machine.observe('onTransition', ->(_ctx) { fired << :onTransition })
machine.observe('onOpen',       ->(_ctx) { fired << :onOpen })

machine.fire('open')
fired  # => [:onTransition, :onOpen]
```

## Introspection

```ruby
machine.all_states       # => every state known to the machine, sorted
machine.all_transitions  # => every declared event, sorted
machine.transitions      # => events available from the current state, sorted
machine.data             # => the machine's data hash
```

## `data`

Attach arbitrary key/value data to the machine; it stays mutable:

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => 'A',
  'transitions' => [],
  'data' => { 'value' => 42 }
)

machine.data['value']   # => 42
machine.data['value'] = 99
machine.data            # => { 'value' => 99 }
```

`data` defaults to `{}`.

## Custom init

By default, `init` is a state name and construction simply starts there (the
implicit `init` transition is a no-op). You can also pass a transition object
— construction **fires** the named init transition, like the TypeScript core:

```ruby
machine = IhelpeeFsm::Machine.new(
  'init' => { 'name' => 'boot', 'to' => 'ready' }  # 'from' defaults to 'none'
)

machine.state        # => 'ready'
machine.all_states   # => ['none', 'ready']
```

With an explicit `from`:

```ruby
{ 'init' => { 'name' => 'boot', 'from' => 'booting', 'to' => 'complete' } }
```

## Exceptions

| Exception                        | When                                                    |
|----------------------------------|---------------------------------------------------------|
| `IhelpeeFsm::InvalidTransition`  | `fire` with an event unavailable in the current state (carries `event` and `from_state`) |
| `ArgumentError`                  | spec is invalid: missing/empty `init`, transition with `to: ''`, empty `from` list, unknown callbacks family |

Exceptions raised inside hooks are **not** swallowed — they propagate to the
caller of `fire`, as expected.

## Tests

From the `ruby/` directory:

```sh
bundle install
rake test
```

Or run a single suite directly:

```sh
ruby -Ilib -Itest test/test_contract.rb   # contract v2 fixtures
ruby -Ilib -Itest test/test_suite.rb      # generic behaviour suite
```

From the repository root, via Docker:

```sh
docker compose -f ruby/docker-compose.yml up --build --abort-on-container-exit
```

## Part of fsm

`ihelpee-fsm` is the Ruby implementation of the multi-language
[fsm](https://github.com/ihelpee/fsm) project. It reads the language-neutral
machine specification (`spec/`) and passes the shared contract tests
(`contracts/`); the TypeScript core (`@ihelpee/fsm`) is the reference
implementation.

## License

Apache-2.0. See [LICENSE](../LICENSE).