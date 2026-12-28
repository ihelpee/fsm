# @ihelpee/fsm

A finite state machine library for JavaScript and TypeScript — the TypeScript
implementation of the multi-language [fsm](https://github.com/ihelpee/fsm) core.

## Installation

```sh
npm install @ihelpee/fsm
```

> Not published on npm yet. Until then, install from a local checkout:

```sh
cd ts
npm install
```

Requires Node.js >= 20. Works in CommonJS and ES module environments, and in
the browser (UMD build included).

```js
const StateMachine = require('@ihelpee/fsm');
// or: import StateMachine from '@ihelpee/fsm';
```

The default export is the `StateMachine` constructor. Named exports include
`StateMachine`, `defineMachine`, `plugins`, `plugin`, `util` and `VERSION`.

## Quick start

```js
import StateMachine from '@ihelpee/fsm';

const fsm = new StateMachine({
  init: 'green',
  transitions: [
    { name: 'warn',  from: 'green',  to: 'yellow' },
    { name: 'panic', from: 'yellow', to: 'red'    },
    { name: 'calm',  from: 'red',    to: 'yellow' },
    { name: 'clear', from: 'yellow', to: 'green'  }
  ]
});

fsm.state;      // 'green'
fsm.warn();
fsm.state;      // 'yellow'
fsm.panic();
fsm.state;      // 'red'
fsm.calm();
fsm.state;      // 'yellow'
```

Every transition becomes an instance method (dashes and underscores are
camelized: `insert-card` becomes `insertCard`). Without an `init`, the machine
starts in the pseudo-state `'none'` and no initial transition fires.

## Transitions

A transition is declared with `name`, `from` and `to`:

```js
{ name: 'warn', from: 'green', to: 'yellow' }
```

**`from` as a list** — reuse the same behavior from multiple states:

```js
{ name: 'eat', from: ['hungry', 'satisfied'], to: 'full' }
```

**Wildcards and defaults** — `from: '*'` (or omitting `from`) allows the
transition from any state; omitting `to` keeps the machine in its current
state (useful for self-transitions and no-op guards):

```js
const fsm = new StateMachine({
  init: 'stopped',
  transitions: [
    { name: 'prepare', from: 'stopped', to: 'ready'   },
    { name: 'start',   from: 'ready',   to: 'running' },
    { name: 'pause',   from: 'running', to: 'paused'  },
    { name: 'stop',    from: '*',       to: 'stopped' }  // from any state
  ]
});
```

**The same name from different states** behaves differently per state — the
mapping is resolved from the current state, falling back to the wildcard `*`
mapping:

```js
const fsm = new StateMachine({
  init: 'hungry',
  transitions: [
    { name: 'eat',  from: 'hungry',    to: 'satisfied' },
    { name: 'eat',  from: 'satisfied', to: 'full'      },
    { name: 'rest', from: '*',         to: 'hungry'    }
  ]
});

fsm.eat();  // hungry -> satisfied
fsm.eat();  // satisfied -> full
fsm.eat();  // throws: no 'eat' mapping for 'full', and no wildcard mapping
```

**Conditional destinations** — `to` may be a function (called with the
transition arguments, bound to the machine) returning the destination state:

```js
const fsm = new StateMachine({
  init: 'A',
  transitions: [
    { name: 'step', from: '*', to: function (n) { return this.skip(n); } }
  ],
  methods: {
    skip: function (amount) {
      const code = this.state.charCodeAt(0);
      return String.fromCharCode(code + (amount || 1));
    }
  }
});

fsm.step(2);  // A -> C
```

An `to` function that returns nothing (or throws when probed by `can()`) makes
the transition invalid.

## Queries: `is`, `can`, `cannot`, `state`

```js
fsm.state;               // the current state (read-only)
fsm.is('yellow');        // true when the current state is 'yellow'
fsm.is(['red', 'yellow']);// true when the current state is one of the list
fsm.can('panic');        // true when 'panic' is available from the current state
fsm.cannot('panic');     // the negation of can()
```

Assigning to `state` throws: use transitions to change state. `can()` never
throws — for conditional destinations the `to` function is evaluated, and a
throw is reported as "not available".

## Introspection

```js
fsm.transitions();      // transitions available from the current state
                        // (state-specific plus wildcard, e.g. ['pause', 'stop'])
fsm.allStates();        // every declared state
fsm.allTransitions();   // every declared transition
```

## Lifecycle

Hooks are ordinary methods on the machine (or on any observer). Each hook
receives a lifecycle context `{ transition, from, to, fsm, event }` followed
by the arguments passed to the transition call.

For a transition named `step` from `A` to `B`, hooks fire in this order:

| #  | Hook                | Fires when                    |
|----|---------------------|-------------------------------|
| 1  | `onBeforeTransition`| always                        |
| 2  | `onBeforeStep`      | always                        |
| 3  | `onLeaveState`      | from ≠ to                     |
| 4  | `onLeaveA`          | from ≠ to (state = from)      |
| 5  | `onTransition`      | always                        |
| 6  | — state change —    | from ≠ to                     |
| 7  | `onEnterState`      | from ≠ to                     |
| 8  | `onEnterB`          | from ≠ to (state = to)        |
| 9  | `onB`               | from ≠ to (state = to)        |
| 10 | `onAfterTransition` | always                        |
| 11 | `onAfterStep`       | always                        |
| 12 | `onStep`            | always                        |

The generic hooks are `onBeforeTransition` / `onAfterTransition` /
`onTransition` (per transition family), `onLeaveState` / `onEnterState`
(per state change). State-scoped hooks are camelized: state `ready` yields
`onLeaveReady`, `onEnterReady` and `onReady`.

```js
const fsm = new StateMachine({
  init: 'off',
  transitions: [
    { name: 'toggle', from: '*', to: 'on' }
  ],
  methods: {
    onBeforeToggle() { console.log('about to toggle'); },
    onLeaveOff()     { console.log('leaving off');     },
    onEnterOn()      { console.log('entered on');      },
    onAfterToggle()  { console.log('toggled');         }
  }
});
```

**Canceling a transition** — any lifecycle hook that returns `false` halts
the transition: subsequent hooks do not run, `fire`/the transition method
returns `false`, and the state depends on where the halt happened (before
step 6 the state is unchanged; after it, the state has already changed).

```js
const fsm = new StateMachine({
  init: 'A',
  transitions: [{ name: 'go', from: 'A', to: 'B' }],
  methods: {
    onBeforeGo() {
      return this.canAfford();  // returning false cancels the transition
    }
  }
});

fsm.go();  // returns false, state stays 'A'
```

Firing an invalid transition, or firing while another transition is still in
progress, throws (overridable via `onInvalidTransition` /
`onPendingTransition`).

## Data

Attach data to the machine as an object or as a function of the constructor
arguments:

```js
const FSM = StateMachine.factory({
  init: 'A',
  transitions: [
    { name: 'step1', from: 'A', to: 'B' },
    { name: 'step2', from: 'B', to: 'C' }
  ],
  data: function (value) {
    return { value: value };
  },
  methods: {
    talk() { return this.state + ' - ' + this.value; }
  }
});

const fsm = new FSM(1);
fsm.value;    // 1
fsm.talk();   // 'A - 1'
fsm.value = 99;  // data is mutable like any property
```

## Custom methods

Any custom behavior lives in `methods` and can read/write machine state:

```js
const fsm = new StateMachine({
  init: 'A',
  transitions: [{ name: 'step1', from: 'A', to: 'B' }],
  methods: {
    talk() { return this.state; }
  }
});
```

## Plugins

Plugins extend the machine with methods, properties, lifecycle observers and
init logic. Pass them in `plugins` — as objects, factory functions, or
configured instances:

```js
const plugin = {
  init(instance) { instance.plugged = true; },
  methods: { foo() { return 'FOO'; } }
};

const fsm = new StateMachine({
  plugins: [plugin]
});

fsm.plugged;  // true
fsm.foo();    // 'FOO'
```

### history

Records the visited states and supports back/forward navigation:

```js
import { plugins } from '@ihelpee/fsm';

const fsm = new StateMachine({
  init: 'solid',
  transitions: [
    { name: 'melt',     from: 'solid',  to: 'liquid' },
    { name: 'freeze',   from: 'liquid', to: 'solid'  },
    { name: 'vaporize', from: 'liquid', to: 'gas'    },
    { name: 'condense', from: 'gas',    to: 'liquid' }
  ],
  plugins: [ plugins.history ]
});

fsm.history;        // ['solid']
fsm.melt();
fsm.history;        // ['solid', 'liquid']
fsm.canHistoryBack; // true
fsm.historyBack();  // back to 'solid'
fsm.historyForward();
fsm.clearHistory();
```

No-op transitions (from = to) are not recorded. Options: `plugins.history({
name, future, max })` renames the fields (`name: 'memory'` yields `memory`,
`canMemoryBack`, `memoryBack()`, `clearMemory()`) and caps the stored history
(default 1000; `max: 0` disables the cap).

### guards

Vetoes transitions before they complete and observes them after:

```js
import { plugins } from '@ihelpee/fsm';

const fsm = new StateMachine({
  init: 'locked',
  transitions: [
    { name: 'unlock', from: 'locked', to: 'unlocked' }
  ],
  plugins: [
    plugins.guards({
      before: [
        ({ transition, from, to }) => hasPermission()  // false (sync or async) cancels
      ],
      after: [
        async ({ transition, from, to }) => audit(to)  // errors propagate to the caller
      ]
    })
  ]
});
```

A `before` hook returning (or resolving to) `false` cancels the transition by
throwing the error built by `errorFactory` (default: the library `Exception`);
a rejected hook propagates as-is. The implicit `init` transition is skipped.

### visualize

Renders the machine as a [Graphviz DOT](https://graphviz.org) graph —
a function, not a registered plugin:

```js
import { plugins } from '@ihelpee/fsm';

const dot = plugins.visualize(fsm, { name: 'ATM' });
// digraph "ATM" {
//   "ready"; ...
//   "ready" -> "pin" [ label=" insert-card " ];
// }
```

`plugins.visualize.dotcfg` builds the dot configuration from a machine and
`plugins.visualize.dotify` renders a configuration to DOT; use them together
when you need to post-process the graph.

### bind-state

Copies the machine state into a field of a target object after every
successful transition, with stale-binding detection:

```js
import { plugins } from '@ihelpee/fsm';

const ui = { status: null };

const fsm = new StateMachine({
  init: 'green',
  transitions: [/* ... */],
  plugins: [ plugins.bindState({ target: ui, field: 'status' }) ]
});

fsm.warn();
ui.status;             // 'yellow'
fsm.assertCurrent('yellow');  // ok
ui.status = 'green';   // changed from outside
fsm.assertCurrent('yellow');  // throws: the binding is stale
fsm.rebind();          // resync the snapshot from the target
```

## TypeScript: `defineMachine`

`defineMachine` is the typed front door: the literal `transitions` array
drives inference of the state union and of one typed method per transition.
Use `as const` to keep the literals narrow.

```ts
import { defineMachine } from '@ihelpee/fsm';

const fsm = defineMachine({
  init: 'solid',
  transitions: [
    { name: 'melt',   from: 'solid',  to: 'liquid' },
    { name: 'freeze', from: 'liquid', to: 'solid'  }
  ] as const
});

fsm.state;        // 'solid' | 'liquid' | 'none'
fsm.melt();       // typed transition method
fsm.freeze();
// fsm.paste();   // compile error: unknown transition
```

Custom data and methods get their own type parameters:

```ts
const fsm = defineMachine<{ count: number }>({
  init: 'off',
  data: { count: 0 },
  transitions: [{ name: 'toggle', from: '*', to: 'on' }] as const,
  methods: {
    onToggle() { /* this.count is typed */ }
  }
});

fsm.count;   // number
```

## Mixing into classes and objects

**`StateMachine.factory`** builds a new class inheriting from a constructor
(or from nothing) with the machine mixed in:

```js
function Alarm(name) {
  this.name = name;
}

const AlarmFSM = StateMachine.factory(Alarm, {
  init: 'green',
  transitions: [
    { name: 'warn',  from: 'green',  to: 'yellow' },
    { name: 'panic', from: 'yellow', to: 'red'    }
  ]
});

const a = new AlarmFSM('A');
a.name;     // 'A'
a.state;    // 'green'
a.warn();
```

Each instance owns its state. `factory` also accepts options alone
(`StateMachine.factory(options)`), returning a class to instantiate.

**`StateMachine.apply`** mixes the machine into an existing object:

```js
let obj = { name: 'alarm' };

obj = StateMachine.apply(obj, {
  init: 'green',
  transitions: [
    { name: 'warn', from: 'green', to: 'yellow' },
    { name: 'calm', from: 'yellow', to: 'green' }
  ]
});

obj.name;    // 'alarm'
obj.warn();
obj.state;   // 'yellow'
```

## Asynchronous lifecycle

Any lifecycle hook — or a conditional `to` function — may return a promise.
When any observer in the chain is asynchronous, the transition method
returns a `Promise<boolean>` with the same contract as the synchronous one
(`true` completed, `false` halted); `await` it. While a transition is pending,
`can()` reports `false` and firing another transition throws.

```js
const fsm = new StateMachine({
  init: 'a',
  transitions: [
    {
      name: 'go',
      from: 'a',
      to: async function () {
        await checkSomething();
        return 'b';
      }
    }
  ],
  methods: {
    async onBeforeGo() {
      await saveBeforeChanging();  // keeps the transition pending
    }
  }
});

await fsm.go();   // resolves true when the transition completed
```

## External observers

Besides `methods`, hooks can be attached dynamically with `observe`:

```js
fsm.observe('onBeforeTransition', function (lifecycle) {
  console.log(lifecycle.event, lifecycle.from, '->', lifecycle.to);
});
```

## Multi-language

This package is the TypeScript implementation of the
[fsm](https://github.com/ihelpee/fsm) multi-language project — the reference
implementation of one finite state machine specification shared across
ecosystems (Go, Rust, Python, Ruby, PHP, Kotlin, Swift and more).

The shared machine specification lives in `spec/` and the language-neutral
[contract tests](https://github.com/ihelpee/fsm/tree/main/contracts) (contract
v2, covering core semantics, lifecycle order, halt, data and `is`) live in
`contracts/`; this package passes them in `test/contract.test.ts`. See the
[root README](https://github.com/ihelpee/fsm) for the full project layout.

## Development

All commands run from the `ts/` folder:

```sh
npm install       # install dependencies
npm test          # run the test suite (jest)
npm run build     # build dist/ (ESM, CJS, UMD + type declarations)
npm run lint      # eslint src test
```

Extras: `npm run coverage`, `npm run test:types` (type-level tests),
`npm run watch`, and `npm run build:prod`. Each language also has a
`docker-compose.yml` that runs its tests in isolation (from the repo root:
`docker compose -f ts/docker-compose.yml up --build --abort-on-container-exit`).

## License

Apache-2.0. See [LICENSE](../LICENSE).