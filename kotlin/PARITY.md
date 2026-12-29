# Kotlin parity audit — fsm

**Verdict: the Kotlin engine is CORRECT for the language-neutral contract, and it is
a faithful port of the TypeScript core for every synchronous, spec-driven
behaviour. It is NOT a byte-for-byte behavioural clone: 19 observable
divergences were found, 4 of them in schema-valid input. Follow-up: the two
schema-valid-input bugs (D13 camelize tail, D18 `is([...])`), plus the halt/
reentrancy/observer cluster (D05 pending `can`, D06 reentrant `fire`, D07/D08
halted init transition, D14 `observe()` append) were CORRECTED in `Machine.kt`
and the remaining divergences are documented port/contract conventions (see
the CORRIGIDAS entries below).**

The Kotlin engine never regresses against the TS core on any documented
guarantee. Where the two disagree, in most cases the Kotlin engine is the one
that matches `contracts/README.md` (which mandates *sorted* introspection and
`event` = the fired event) while the TS core follows its own historical
behaviour. Those cases are marked **PARIDADE COM O CONTRATO / DIVERGÊNCIA DO TS**.

Audited files (production code untouched):

- `kotlin/src/main/kotlin/io/github/ihelpee/fsm/Machine.kt` (315 lines at audit time; now 384)
- `kotlin/src/test/kotlin/io/github/ihelpee/fsm/ContractTest.kt`
- `kotlin/src/test/kotlin/io/github/ihelpee/fsm/SuiteTest.kt`
- reference: `ts/src/jsm.ts`, `ts/src/config/config.ts`, `ts/src/app/app.ts`,
  `ts/src/util/camelize.ts`, `ts/test/`

## How this was proved

Reference side — probed the built TS bundle directly, never the source:

```sh
cd ts && node -e "const SM=require('./dist/cjs/index').default; ..."
```

Kotlin side — `kotlin/src/test/kotlin/io/github/ihelpee/fsm/ParityTest.kt`
(65 new tests; each names the probe that produced its expectation).

Both suites run in Docker, no local toolchain:

```sh
cd /Volumes/dev/ihelpee/fsm-core && \
docker compose -f kotlin/docker-compose.yml up --build \
  --abort-on-container-exit --force-recreate
```

### Counts

| Suite | Tests | Failures | Errors |
|---|---|---|---|
| `ContractTest` (fixtures `spec/examples/*.json`) | 30 | 0 | 0 |
| `SuiteTest` (portable tier-1 suite) | 27 | 0 | 0 |
| **`ParityTest` (this audit)** | **65** | **0** | **0** |
| **Total** | **122** | **0** | **0** |

Reference side for comparison: `cd ts && npx jest` → **163 passed, 163 total**,
25 suites.

`ParityTest` splits into `p01`–`p46` (agreement) and `d01`–`d19` (divergence).
The `d` tests pin the Kotlin engine's *actual* behaviour and carry the TS
evidence in a comment — they document, they do not correct. Exception: the
follow-up CORRECTED D13, D18, D05, D06, D07, D08 and D14 in production code,
and their tests (`d13_kotlinCamelizeLowersTheTailOfCamelizedWords`,
`d18_kotlinIsAcceptsArrayMembership`, `d05_canIsFalseDuringALifecycleHook`,
`d06_reentrantFireThrowsPendingTransition`,
`d07_vetoedInitTransitionLeavesTheStateAtThePseudoState`,
`d08_vetoedCustomInitTransitionLeavesTheStateAtItsFrom`,
`d14_observeAccumulatesObserversOnTheSameId`) now assert parity with the TS
core.

---

## Parity table

Legend: **PARIDADE** — both engines agree. **PARIDADE (contrato)** — the Kotlin
engine and `contracts/README.md` agree, the TS core does not. **DIVERGÊNCIA** —
real behavioural difference. **NÃO APLICÁVEL** — no Kotlin counterpart exists.

### Construction and state

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 1 | `state` starts at `spec.init` | `'green'` | `"green"` | **PARIDADE** |
| 2 | `is(target)` single state | `is('green')→true` | `` is("green")→true `` | **PARIDADE** |
| 3 | `is([...])` array membership | `is(['green','red'])→true` | `is(listOf("green","red"))→true` | **CORRIGIDA (paridade)** D18 |
| 4 | `init` absent | falls back to `'none'`, constructs | `IllegalStateException` | **DIVERGÊNCIA** D15 (out of schema) |
| 5 | `init: ''` | construction throws | `IllegalArgumentException` | **PARIDADE** (both reject) |
| 6 | implicit init transition fires at construction, from the pseudo-state | `onBeforeTransition(init,none,solid)` | same, `ctx = (init, none, solid)` | **PARIDADE** |
| 7 | hooks not listing `init` stay silent during construction | `[]` | `[]` | **PARIDADE** |
| 8 | custom init `{name,from,to}` runs its full lifecycle | 10 hooks in queue order | identical 10 hooks | **PARIDADE** |
| 9 | custom init does not register `'none'` | `['booting','complete']` | `["booting","complete"]` | **PARIDADE** |
| 10 | custom init without `name` | throws | `IllegalArgumentException` | **PARIDADE** |
| 11 | custom init with `from` but no `to` | throws `transition is invalid…` | state becomes `""` | **DIVERGÊNCIA** D09 |
| 12 | init state registered even if never a `from` | `['none','ZZZ','A','B']` | `["A","B","ZZZ"]` (no `none`) | **DIVERGÊNCIA** D02 |
| 13 | halted init transition (string `init`) | state stays `'none'` | state stays `"none"` | **CORRIGIDA (paridade)** D07 |
| 14 | halted custom init transition | state stays `'booting'` | state stays `"booting"` | **CORRIGIDA (paridade)** D08 |

### Transition resolution

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 15 | state-specific mapping beats wildcard | `'specific'` | `"specific"` | **PARIDADE** |
| 16 | precedence is declaration-order independent | `'specific'` | `"specific"` | **PARIDADE** |
| 17 | `from: '*'` available from every state | yes | yes | **PARIDADE** |
| 18 | missing `from` ≡ `from: '*'` | yes | yes | **PARIDADE** |
| 19 | `to: '*'` is a no-op, returns `true` | `true`, state unchanged | `true`, state unchanged | **PARIDADE** |
| 20 | missing `to` ≡ `to: '*'` | yes | yes | **PARIDADE** |
| 21 | issue #64: `from:'*'`, no `to`, repeated | never changes state | never changes state | **PARIDADE** |
| 22 | one event from several states | resolves per state | resolves per state | **PARIDADE** |
| 23 | same event name from different states | per-state resolution | per-state resolution | **PARIDADE** |
| 24 | event declared only from *another* state | `can→false`, fire throws | `can→false`, fire throws | **PARIDADE** |
| 25 | destination that is only a `to` becomes a state | `['none','A','ghost']` | contains `"ghost"` | **PARIDADE** |
| 26 | `'*'` is never itself a state | `['none','A','B']` | `["A","B"]` | **PARIDADE** (modulo D02) |
| 27 | `to: ''` | falsy → no-op, `''` not a state | real destination state `""` | **DIVERGÊNCIA** D10 (out of schema) |
| 28 | `from: []` | accepted, `can→false` | `IllegalArgumentException` | **DIVERGÊNCIA** D11 (out of schema) |
| 29 | `from` neither string nor list | `TypeError: label.split…` | `IllegalStateException` | **PARIDADE** (both reject) |

### Lifecycle: the 12-slot queue

The fixed queue, hook ids and firing conditions are **identical** in both
engines. Verified slot by slot.

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 30 | full order, changing transition | 11 hooks in queue order | identical | **PARIDADE** |
| 31 | halt at each of the 11 slots | vetoed slot is the last to run | identical for all 11 | **PARIDADE** |
| 32 | halt at slots 1–5 → state unchanged | `'none'` | `"none"` | **PARIDADE** |
| 33 | halt at slots 7–12 → state already changed | `'complete'` | `"complete"` | **PARIDADE** |
| 34 | no-op (from == to) skips families 3,4,7,8,9 | 6 hooks run | same 6 hooks | **PARIDADE** |
| 35 | only the boolean `false` halts (`0`,`null`,`""` continue) | `true` | `true` | **PARIDADE** |
| 36 | hook exception is propagated, not swallowed | `throw oops` | `throw oops` | **PARIDADE** |
| 37 | exception after the state change leaves state changed, not stuck pending | state `'A'`, later fire = invalid | same | **PARIDADE** |
| 38 | construction hook that throws aborts construction | constructor throws | constructor throws | **PARIDADE** |
| 39 | `LifecycleContext.transition` == the fired event | `'go'` | `"go"` | **PARIDADE** |
| 40 | `LifecycleContext.event` | `'onBeforeGo'` (mutated per slot) | `"go"` (the event) | **PARIDADE (contrato)** D04 |
| 41 | `fire()` return type | leaks the last hook's value (`42`, `null`, `7`) | strict `Boolean` | **PARIDADE (contrato)** D19 |

### Introspection

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 42 | `transitions()` content | state-specific + wildcard | same set | **PARIDADE** |
| 43 | `transitions()` order | declaration order, **with duplicates** | sorted, deduplicated | **PARIDADE (contrato)** D01 |
| 44 | `allStates()` content | includes `'none'` | omits `'none'` | **DIVERGÊNCIA** D02 |
| 45 | `allStates()` order | declaration order | sorted | **PARIDADE (contrato)** D01 |
| 46 | `allTransitions()` content | includes implicit `'init'` | excludes it | **DIVERGÊNCIA** D03 |
| 47 | `allTransitions()` order | declaration order | sorted | **PARIDADE (contrato)** D01 |
| 48 | `can()`/`cannot()` for the current state | `true`/`false` per state | same | **PARIDADE** |
| 49 | unknown event never crashes `can` | `false` | `false` | **PARIDADE** |
| 50 | `can()` during a lifecycle hook | `false` (pending) | `false` (pending flag) | **CORRIGIDA (paridade)** D05 |

### Errors and reentrancy

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 51 | invalid transition raises, state unchanged | `Exception`, state `'none'` | `InvalidTransition`, state `"none"` | **PARIDADE** |
| 52 | error carries event + from state | `transition`,`from` | `event`,`fromState` | **PARIDADE** |
| 53 | direct state assignment | setter throws at runtime | `private set`, compile error | **NÃO APLICÁVEL** D17 |
| 54 | reentrant fire inside a hook | throws `…still in progress`, state `'none'` | throws `PendingTransition`; state `'none'` when uncaught | **CORRIGIDA (paridade)** D06 |
| 55 | reserved transition names | rejected (`…is reserved`) | accepted (no dynamic dispatch) | **NÃO APLICÁVEL** D12 |
| 56 | prototype pollution (`__proto__` as state) | guarded (null-prototype maps) | not applicable (no prototypes) | **NÃO APLICÁVEL** |

### Camelization

Hook ids are built from the camelize target. TS: `camelize` then
`camelize.prepended`. Kotlin: `Machine.cap()`.

| # | Input | TS hook id | Kotlin hook id | Verdict |
|---|---|---|---|---|
| 57 | event `open` | `onBeforeOpen` | `onBeforeOpen` | **PARIDADE** |
| 58 | event `do-with-dash` | `onBeforeDoWithDash` | `onBeforeDoWithDash` | **PARIDADE** |
| 59 | event `do_with_underscore` | `onBeforeDoWithUnderscore` | `onBeforeDoWithUnderscore` | **PARIDADE** |
| 60 | event `GO` (single word, all caps) | `onBeforeGo` | `onBeforeGo` | **PARIDADE** |
| 61 | event `a_b` | `onBeforeAB` | `onBeforeAB` | **PARIDADE** |
| 62 | state `has-dash` | `onLeaveHasDash` | `onLeaveHasDash` | **PARIDADE** |
| 63 | event `has_UPPER` | `onBeforeHasUpper` | `onBeforeHasUpper` | **CORRIGIDA (paridade)** D13 |
| 64 | event `WORD_with_CASE` | `onBeforeWordWithCase` | `onBeforeWordWithCase` | **CORRIGIDA (paridade)** D13 |

### Data

| # | Behaviour | TypeScript core | Kotlin engine | Verdict |
|---|---|---|---|---|
| 65 | `spec.data` object readable | mixed onto the instance | `data["author"]` | **PARIDADE** |
| 66 | data survives transitions | yes | yes | **PARIDADE** |
| 67 | `data` as a function | called, result mixed in | dropped (`emptyMap()`) | **DIVERGÊNCIA** D16 (out of schema) |
| 68 | `data` as an array | mixed as indexed props | dropped | **DIVERGÊNCIA** D16 (out of schema) |

---

## Divergences in detail

Each entry gives the evidence from both sides.

### D01 — introspection order and duplicates (TS diverges from the contract)

`contracts/README.md` v2 requires `transitions()`, `allStates()` and
`allTransitions()` **sorted**. The TS core returns declaration order and, worse,
duplicates an event that is declared both state-specifically and under the
wildcard.

TS probe:

```js
const f = new SM({init:'A',transitions:[
  {name:'zeta',from:'A',to:'B'},{name:'alpha',from:'A',to:'C'},
  {name:'mid',from:'*',to:'A'},{name:'zeta',from:'*',to:'A'}]});
f.transitions()      // ["zeta","alpha","mid","zeta"]  <- unsorted, "zeta" twice
f.allTransitions()   // ["init","zeta","alpha","mid"]  <- unsorted
```

Cause: `config.ts` `transitionsFor` is
`Object.keys(map[state]).concat(Object.keys(map[wildcard]))` — two separate key
lists, so a name present in both appears twice; `states`/`transitions` are plain
push-ordered arrays.

Kotlin (`Machine.transitions()`): `(map[state]?.keys + wildcard.keys).sorted()`,
over sets, so the duplicate collapses and the result is sorted.

**Verdict: the Kotlin engine is right here; the TS core contradicts its own
written contract.** No Kotlin change warranted.

### D02 — `allStates()` and the `'none'` pseudo-state

TS probe: `new SM({init:'green',transitions:[warn green→yellow, …]}).allStates()`
→ `["none","green","yellow","red","done"]`. Kotlin → `["done","green","red","yellow"]`.

Two differences: `'none'` is absent, and the order is sorted.

The `'none'` omission is an explicit, documented decision in
`kotlin/README.md`: *"the Kotlin port starts from the declared states: the
pseudo-state `'none'` the TypeScript core uses as the implicit `init` origin is
not listed in `allStates()`"*.

Worth noting the Kotlin engine is *more* self-consistent than the TS core here.
The TS core registers `'none'` even when the machine never uses it:

```js
new SM({init:'ZZZ',transitions:[{name:'go',from:'A',to:'B'}]}).allStates()
// ["none","ZZZ","A","B"]  <- 'none' is in the list but is never a real state
```

Kotlin registers the init state without the phantom `'none'` (proved by P43).

This matches the finding reported for the Python port (`all_states` omitting an
initial state never declared as `from`), but note the Kotlin engine does **not**
have that specific bug: P43/P44 prove Kotlin registers the init state in both
cases — it only omits the separate `'none'` sentinel.

**Verdict: documented intentional divergence. Acceptable.**

### D03 — `allTransitions()` and the implicit `'init'` event

TS probe → `["init","warn","panic","calm","clear","finish"]`. Kotlin →
`["calm","clear","finish","panic","warn"]`.

The TS core's implicit init transition is a real registered transition
(`config.ts` `configureInitTransition` → `mapTransition` → `addTransition`), so
`'init'` leaks into the public list. Kotlin excludes it, again documented in
`kotlin/README.md`.

**Verdict: documented intentional divergence. Acceptable** — though it means a
Kotlin machine cannot observe the init transition through `allTransitions()`,
only through a hook.

### D04 — `LifecycleContext.event` (TS mutates it per slot)

TS probe — the same context object is mutated as the queue advances, so
`event` ends up holding the *hook id*, not the event:

```
{hook:'onBeforeTransition', event:'onBeforeTransition', transition:'go'}
{hook:'onBeforeGo',         event:'onBeforeGo',         transition:'go'}
{hook:'onTransition',       event:'onTransition',       transition:'go'}
{hook:'onAfterGo',          event:'onAfterGo',          transition:'go'}
{hook:'onGo',               event:'onGo',               transition:'go'}
```

Cause: `jsm.ts` `observeEvents` does `args[0].event = eventName` before each
slot, on a single shared `LifecycleContext`.

`contracts/README.md` says: *"Each hook receives the lifecycle context
`{ event, from, to, transition }` (`event`/`transition` = the event being
fired)"*. Kotlin satisfies that literally: `event == transition == "go"`.

**Verdict: Kotlin matches the contract; the TS core violates it.** Any TS code
relying on `ctx.event` as a hook discriminator is relying on undocumented
behaviour.

### D05 — `can()` during a lifecycle hook

TS probe: inside `onBeforeGo`, `can('go') === false` and
`_fsm.isPending() === true` (`jsm.ts` `can()` returns `false` when pending;
`ts/test/introspection.test.ts` "can is always false during lifecycle events"
asserts exactly this).

Kotlin has no `pending` flag at all, so `can()` answers purely from the current
state — at slot 1 the state has not changed yet, so `can("go")` is `true`.

This is the most consequential Kotlin divergence: it is the guard against
re-entrant transitions. See D06 for what it permits.

**CORRIGIDA (paridade).** Re-probe (node against `ts/dist/cjs`) confirmed the
TS behaviour, including inside an INIT hook: `can()` false, `isPending()` true.
`Machine.kt` now carries a `private var pending: Boolean`, set `true` at the
start of `runLifecycle` (which covers the implicit init transition too, since
construction runs it) and cleared in a `finally` — the Kotlin twin of
`jsm.ts` `beginTransit`/`endTransit`/`failTransit`. `can()` (and therefore
`cannot()`) short-circuits to `false` while pending. Test:
`d05_canIsFalseDuringALifecycleHook`.

### D06 — reentrant `fire` inside a hook

TS probe:

```js
methods:{ onBeforeStep(){ fsm.other(); } }
// throws "transition is invalid while previous transition is still in progress"
// final state: 'none' — the whole outer transition is cancelled
```

Kotlin: no pending flag, so the nested `fire("other")` is accepted and returns
`true`. It moves the state to `"X"`. When the outer transition resumes it
re-assigns its own destination, so the state ends at `"A"` — the nested change
is **silently discarded**, and the outer call still returns `true`.

Neither engine reports an error, but they disagree about which transition wins,
and Kotlin loses information quietly.

**CORRIGIDA (paridade).** Re-probe (node against `ts/dist/cjs`) established
the full TS semantics: the pending error is thrown by
`onPendingTransition` (jsm.ts:442-444) with message *"transition is invalid
while previous transition is still in progress"*; when the hook CATCHES it,
the outer transition completes normally (state `'A'`); when it does NOT, the
error propagates through the outer call, the state stays `'none'` and
`isPending()` is false afterwards — the machine is usable again. `fire()` now
throws a new `PendingTransition` (the engine's idiom: a dedicated exception
per fire-time failure, next to `InvalidTransition`) carrying that message,
checked AFTER destination resolution (jsm.ts `transit` checks `!to` before
`isPending()`), and the `finally` in `runLifecycle` clears `pending` even when
the error propagates. Test: `d06_reentrantFireThrowsPendingTransition`.

### D07 / D08 — a vetoed init transition

TS probe:

```js
// string init
new SM({init:'A',transitions:[…],methods:{onBeforeTransition:()=>false}}).state
// 'none' — doTransit never ran
// custom init
new SM({init:{name:'boot',from:'booting',to:'complete'},…,
        methods:{onBeforeTransition:()=>false}}).state
// 'booting'
```

Kotlin `Machine.init` assigns `state = initSpec` **before** calling
`runLifecycle` (string form), or calls `runLifecycle` and then assigns
`state = to` unconditionally (custom form), discarding its `Boolean` result.

So a veto during construction cannot stop the machine from reaching its init
state. The contract's halt rule ("halts before the state-change step leave the
state unchanged") is therefore violated for the init transition specifically —
although the contract also says runners must reset the hook log after
construction, so init-time halting is not a mandated scenario.

**CORRIGIDA (paridade).** Re-probe (node against `ts/dist/cjs`) established
the exact TS semantics — the state change is the lifecycle's slot 6
(`doTransit`), and a veto anywhere before it leaves the machine at the
pre-init state:

| probe | TS state |
|---|---|
| `init:'A'` veto at `onBeforeTransition` | `'none'` |
| `init:'A'` veto at `onEnterState` (slot 7, after slot 6) | `'A'` |
| `init:{name:'boot',from:'booting',to:'complete'}` veto at `onBeforeTransition` | `'booting'` |
| `init:{name:'boot',to:'A'}` (no `from`) veto at `onBeforeTransition` | `'none'` |
| `init:{name:'boot',from:'booting',to:'complete'}` veto at `onEnterState` | `'complete'` |

`Machine.kt` no longer assigns the init state before the lifecycle: the
string form starts at `PSEUDO_STATE` ('none') and the custom form at its
`from` (or 'none'), and the init lifecycle's slot 6 moves the state to the
destination — exactly the TS structure (`jsm.ts` constructor `state =
config.init.from`; `doTransit` is the slot-6 observer). A veto before slot 6
therefore leaves the state at the pre-init value, a veto after it leaves the
state at the destination, matching every row above. Tests:
`d07_vetoedInitTransitionLeavesTheStateAtThePseudoState`,
`d08_vetoedCustomInitTransitionLeavesTheStateAtItsFrom`.

### D09 / D10 / D11 / D15 / D16 — spec-invalid inputs handled differently

All five concern input the schema rejects, so no valid machine is affected.

| id | Input | TS | Kotlin | Schema |
|---|---|---|---|---|
| D09 | `init:{name,from}` (no `to`) | throws | state `""` | `to` required |
| D10 | `to:''` | falsy → no-op | real state `""` | `minLength 1` |
| D11 | `from:[]` | accepted, `can→false` | `IllegalArgumentException` | `minItems 1` |
| D15 | `init` absent | state `'none'` | `IllegalStateException` | `init` required |
| D16 | `data` not an object | called/mixed | dropped | `type: object` |

D11 also exposes a **documentation bug**: `kotlin/README.md` claims an empty
`from` list raises `IllegalStateException`, but the engine uses `require(...)`,
which throws `IllegalArgumentException`. The test caught this. **CORRIGIDA:
`kotlin/README.md` now documents `IllegalArgumentException` for the empty
`from` list.**

**Verdict: real divergences, all on schema-invalid input. D11's README claim
is corrected (documentation only — no production code was changed).**

### D12 / D17 / D18 — no Kotlin counterpart

- **D12 reserved names.** TS rejects `state`, `is`, `can`, `observe`,
  `transitions`, `toString`, `constructor`, `valueOf`, `hasOwnProperty`,
  `allStates`, `allTransitions`, `onInvalidTransition`, `prototype` because
  transition names become instance methods (`config.ts` `RESERVED_NAMES`,
  checked against `camelize(name)`). Kotlin reads a spec map and exposes
  `fire(event)`, so no name can collide. `contracts/SUITE.md` already limits
  this to *"where the language has the concept"*. **Not applicable.**
- **D13 direct state assignment.** TS throws `'use transitions to change state'`
  from a setter; Kotlin's `private set` makes it a compile error. **Not
  applicable** — stronger than the TS guarantee.
- **D18 `is([...])`.** TS supports array membership; Kotlin took a single
  string. **CORRIGIDA**: `Machine.kt` now exposes `is(targets: List<String>)`
  (membership), matching the TS core — SUITE.md tier 1 lists `is` as portable.

### D13 — camelize lowercases the tail of later words — CORRIGIDA (paridade)

TS `camelize` lowercases every word after the first:

```js
camelize('has_UPPER')      // 'hasUpper'      -> onBeforeHasUpper
camelize('WORD_with_CASE') // 'wordWithCase'  -> onBeforeWordWithCase
camelize('a_b')            // 'aB'            -> onBeforeAB
camelize('GO')             // 'go'            -> onBeforeGo
```

`ts/src/util/camelize.ts`:

```js
result += word.charAt(0).toUpperCase() + word.substring(1).toLowerCase();
//                              ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

Kotlin `Machine.cap()` uppercases only the first character and leaves the rest:

```kotlin
words.drop(1).joinToString("") { it.replaceFirstChar { c -> c.uppercase() } }
// 'has_UPPER' -> 'hasUPPER'  -> onBeforeHasUPPER
```

Probe result: a hook registered under the TS id `onBeforeHasUpper` never fires
in Kotlin; only `onBeforeHasUPPER` does. This is **schema-valid input** —
`machine.schema.json` allows `^[A-Za-z][A-Za-z0-9_]*$`, so `has_UPPER` is a
legal event name.

Note the single-word all-caps case (`GO` → `onBeforeGo`) **does** agree, which
is the specific case raised in the addendum; the disagreement is limited to
multi-word names whose later words are not already lowercase.

**CORRIGIDA — `Machine.cap()` now replicates `ts/src/util/camelize.ts` exactly:
the first word is lowercased and every later word takes `first.uppercase() +
rest.lowercase()` (single-word lowercase targets are still returned
untouched). Evidence (node probe against `ts/dist/cjs`):
`camelize('has_UPPER')==='hasUpper'`, `camelize('WORD_with_CASE')==='wordWithCase'`,
`camelize.prepended('onBefore','has_UPPER')==='onBeforeHasUpper'`,
`camelize.prepended('onBefore','WORD_with_CASE')==='onBeforeWordWithCase'`.
`ParityTest.d13_kotlinCamelizeLowersTheTailOfCamelizedWords` now asserts the
TS ids fire in Kotlin.**

### D14 — `observe()` replaces instead of appending

TS keeps a list of observers and runs all of them per slot, in attach order; a
`false` from the first halts before the second runs. Kotlin's
`observers[hookId] = hook` replaces.

`observe()` is TypeScript-only per SUITE.md tier 3, but the Kotlin engine
exposes it, so the semantics differ observably for anyone using it.

**CORRIGIDA (paridade).** Re-probe (node against `ts/dist/cjs`):
`observe('onBeforeGo', a)` + `observe('onBeforeGo', b)` → both run, order
`["first","second"]`; a `false` from the first halts the queue before the
second runs (`go()` false, state `'A'`); observers on different ids run per
SLOT, not per attach order. `Machine.kt` now stores observers as a per-id
`MutableList` and `observe()` appends; `runHook` runs all of them and stops at
the first `false` (the `active()` check still sees the id via
`containsKey`). Test: `d14_observeAccumulatesObserversOnTheSameId`.

### D19 — `fire()` return value (Kotlin is stricter)

TS threads the last observer's return value out of `observeEvents` into
`endTransit(previousResult)`, so `fire()` leaks it:

```js
methods:{ onBeforeGo(){ return 42; } }
fsm.go()  // 42, typeof 'number'
// two hooks returning 1, 'str', null -> fsm.go() === null
// no-op transition with a hook returning 7 -> fsm.go() === 7
```

Only a literal `false` short-circuits to a real `false`; anything else becomes
the return value. `jsm.ts`'s own doc comment promises *"true when the
transition completed synchronously; false when a lifecycle observer halted it"*
— a boolean contract the implementation does not keep.

Kotlin `runLifecycle` returns the hard-coded `true`/`false`, so `fire(): Boolean`
is honest.

**Verdict: Kotlin matches the documented contract; the TS core violates it.**

---

## Explicitly out of scope (TS-only, per `contracts/SUITE.md` tier 3)

Confirmed absent from the Kotlin engine by design; not counted as divergences:

- **async / promise lifecycle** — `jsm.ts` returns `Promise<boolean>` when any
  observer is async. The contract is synchronous-only.
- **conditional destinations** (`to` as a function) — TS resolves them in
  `seek()` and adds the resolved state dynamically; also probes safely in
  `can()`. The schema types `to` as `string`, so this is out of contract.
- **plugins** — `history`, `visualize`, `bindState`, `guards` (confirmed
  present in the TS bundle's `plugins` export). The guards plugin's veto
  semantics *are* the lifecycle halt mechanism, which is covered above.
- **`defineMachine`** typed API, **`factory`/`apply`**, **`goto`** — TS-specific
  construction surface.
- **prototype-pollution guards** — JavaScript-specific; the TS core uses
  `Object.create(null)` maps (`config.ts`), Kotlin has no prototypes.
- **`observeUnchangedState`** — TS option that runs families 3/4/7/8/9 even when
  `from == to`. Not in the schema; Kotlin always skips them.

---

## Recommendations

1. **D13 (camelize tail)** — the only divergence that silently breaks hooks on
   *schema-valid* input. ~~Worth aligning `Machine.cap()` with TS `camelize`~~
   **DONE: `Machine.cap()` now replicates TS `camelize`; D13 corrigida.**
2. **D11 (README)** — `kotlin/README.md` said `IllegalStateException` for an
   empty `from` list; the engine throws `IllegalArgumentException`.
   **DONE: README corrigido.**
3. **D05/D06 (pending flag)** — ~~if reentrancy protection is wanted, Kotlin
   needs a pending guard. If not, document that hooks must not fire other
   events.~~ **DONE: `pending` flag adicionado a `Machine.kt`; D05/D06
   corrigidas (`can()` false durante o lifecycle, fire reentrante lança
   `PendingTransition`).**
4. **D01/D03/D04/D19** — no Kotlin action. Here the TS core is the one that
   departs from `contracts/README.md`; the contract is what other ports
   implement, so Kotlin is the model case.
5. **D18 (`is([...])`)** — ~~optional convenience overload~~ **DONE:
   `is(targets: List<String>)` overload adicionado; D18 corrigida.**
6. **D07/D08 (halt no init)** — **DONE: o init agora parte do estado
   pré-init (pseudo-state / `from`) e o slot 6 do lifecycle move o estado;
   D07/D08 corrigidas.**
7. **D14 (`observe()` append)** — **DONE: observers acumulam por id e todos
   rodam em ordem de registro; D14 corrigida.**

## Reproducing

```sh
# reference side
cd /Volumes/dev/ihelpee/fsm-core/ts && npx jest          # 163/163
cd /Volumes/dev/ihelpee/fsm-core/ts && node -e \
  "const SM=require('./dist/cjs/index').default; /* probes above */"

# Kotlin side (Docker only — no local toolchain)
cd /Volumes/dev/ihelpee/fsm-core && \
docker compose -f kotlin/docker-compose.yml up --build \
  --abort-on-container-exit --force-recreate
# results: kotlin/build/test-results/test/*.xml -> 122 tests, 0 failures
```
