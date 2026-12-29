# PARITY.md — Python engine vs TypeScript reference core

**Scope**: `python/ihelpee_fsm/__init__.py` (+ `tests/test_contract.py`,
`tests/test_suite.py`) vs the TypeScript reference (`ts/src/jsm.ts`,
`ts/src/config/config.ts`, `ts/src/app/app.ts`, `ts/src/util/camelize.ts`,
`ts/test/`).

**Method**: every behaviour was first **probed against the compiled TS core**
(`cd ts && node -e "...require('./dist/cjs/index.js')"`, probes P1–P59,
2026-12-28) and then asserted on the Python engine in
`tests/test_parity.py` (26 proof tests: 24 parity-proven, 2 documented
divergences as `xfail`; the original 3rd xfail — real divergence D1/#21 — was
**fixed** in the engine and promoted to a parity-proven test).

**Verdicts**: ✅ PARIDADE · ❌ DIVERGÊNCIA (evidence on both sides) ·
⚠️ DIVERGÊNCIA DOCUMENTADA (deliberate parity decision) · ➖ NÃO APLICÁVEL.

## Result table

| # | Behaviour | TS core (evidence) | Python engine | Veredito |
|---|-----------|--------------------|---------------|----------|
| 1 | Transition resolution: state-specific mapping beats wildcard | `config.transitionFor`: `map[state][t] || map[wildcard][t]`; probe P58: eat a→b + eat *→a from 'a' lands on 'b' | `_map.get(state).get(event)` then `_wildcard` | ✅ PARIDADE — `test_state_specific_mapping_wins_over_wildcard` |
| 2 | `from: '*'` enables event from every state | `configureTransitions`: from defaults to wildcard; probes P27/P43 | `from` default `WILDCARD`; `_wildcard[name]` | ✅ PARIDADE — `test_wildcard_from_resolves_from_every_state`, suite `test_missing_from_allows_transition_from_any_state` |
| 3 | Missing `from` = wildcard | config.ts line 209: `[transition.from || wildcard]`; probe P27: `{name:'s',to:'B'}` available from 'A' | same default | ✅ PARIDADE — `test_missing_from_is_wildcard` |
| 4 | Missing `to` = no-op (stay) | config.ts line 210: `to = transition.to \|\| wildcard`; jsm `seek`: `to === wildcard → this.state`; probe P28: can=true, fire=true, state kept | `to is None → WILDCARD`; `fire`: `to == WILDCARD → to = self.state` | ✅ PARIDADE — `test_missing_to_is_noop_wildcard_destination`, suite `test_missing_to_allows_noop_transitions` |
| 5 | `to: '*'` literal = no-op | probe P55: can=true, fire=true, state 'A' | same | ✅ PARIDADE — `test_to_wildcard_string_is_noop` |
| 6 | Destination state registered even if never a `from` | `transit()` line 219 `config.addState(to)` before lifecycle; probe P59: after halt at onBeforeTransition allStates already contains destination | `_add_state(to)` at declaration + at doTransit step | ✅ PARIDADE — `test_destination_state_is_registered_even_if_never_a_from` |
| 7 | `can()` true for no-op transitions | probe P38: can('stay')=true | `can` checks map membership only | ✅ PARIDADE — `test_can_is_true_for_noop_transitions` |
| 8 | `can()` false for unknown / other-state events | probes P39/P40: false | same | ✅ PARIDADE — `test_can_is_false_for_unknown_and_other_state_events` |
| 9 | Invalid fire: error + state unchanged | `onInvalidTransition` throws Exception; state untouched (transit checks `!to` before beginTransit) | raises `InvalidTransition(event, from_state)`, no state change, no flag set | ✅ PARIDADE — `test_invalid_transition_raises_and_state_unchanged`, `test_fire_after_invalid_transition_still_works` |
| 10 | 12-position lifecycle queue order | probes P5/P9/P10/P23: onBeforeTransition, onBefore\<E\>, onLeaveState, onLeave\<from\>, onTransition, **doTransit**, onEnterState, onEnter\<to\>, on\<to\>, onAfterTransition, onAfter\<E\>, on\<E\> | identical `steps` list in `_run_lifecycle` | ✅ PARIDADE — `test_full_lifecycle_queue_order_matches_ts` |
| 11 | Halt before doTransit: state unchanged, fire=False | probe P5: veto onLeaveNone/onTransition → ret=false, state='none' | `_run_lifecycle` returns True → `fire` returns False before step None | ✅ PARIDADE — `test_halt_before_state_change_keeps_state` |
| 12 | Halt after doTransit: state ALREADY changed | probe P5: veto onEnterState/onEnterComplete/onComplete/onAfterTransition → state='complete', ret=false | doTransit step sets `self.state = to` at position 6 | ✅ PARIDADE — `test_halt_after_state_change_state_already_changed` |
| 13 | Only literal `False` halts; truthy/falsy-other continues | probe P12a/P31: 'hello'/null/0 continue; only `=== false` halts (jsm line 411) | `hook(ctx) is False` | ✅ PARIDADE — covered in `test_fire_returns_bool_not_last_observer_value` |
| 14 | No-op (from==to) skips enter/leave/on\<state\> steps | probe P9: only always-steps run | `only_when_changed` flag per step | ✅ PARIDADE — `test_noop_transition_skips_enter_leave_steps` |
| 15 | Hook exceptions propagate, machine not stuck | issue #17 + `failTransit` clears pending (jsm line 271, #171 sync twin) | exception propagates; no flag set; machine reusable | ✅ PARIDADE — `test_exceptions_in_hooks_propagate_and_do_not_stick` |
| 16 | Hook-id camelization | `camelize.ts`: split `[_-]`, lowercase first word, Title+lower rest; probes P7/P19/P47: SECOND_STATE→onBeforeSecondState, has-dash→onLeaveHasDash, UNDER_score→onEnterUnderScore | `_camel` + `_cap`: identical algorithm and edge cases (verified side by side: '', 'foo', 'Foo', 'x-y-z', 'TRAIL_', '_lead') | ✅ PARIDADE — `test_hook_ids_camelized_like_ts_core` |
| 17 | `data` readable & mutable | probe P8/P21: mixed into instance, mutations persist | `self.data` dict (contract v2 allows idiomatic accessor) | ✅ PARIDADE — `test_data_readable_and_mutable` |
| 18 | Custom init transition `{name, from, to}` fires full lifecycle at construction, camelized ids | probe P51: onBeforeDoBoot...onDoBoot in queue order, from defaults 'none' | `_init_transition` path + `hooks=` ctor arg | ✅ PARIDADE — `test_custom_init_transition_runs_full_lifecycle_in_order`, suite `test_lifecycle_hooks_for_custom_init_transition` |
| 19 | `is(target)` | `is()` accepts string OR array (jsm line 49); probes: `is(['A','B'])`=True, `is(['Z'])`=False, `is([])`=False | `is_state(target)` accepts `Union[str, List[str]]` with membership (Ruby-style: `target if isinstance(target, list) else ...`) | ✅ CORRIGIDA (ADAPTADA) — `test_is_state_accepts_string_and_list` |
| 20 | Implicit `init` lifecycle at construction | probes P2/P24/P29 (node): with `init:'A'` TS STILL fires none→A lifecycle at construction (onBeforeTransition…onInit), 'none' joins allStates, 'init' joins allTransitions | no implicit init; explicit `init` required (ValueError otherwise) | ⚠️ DIVERGÊNCIA DOCUMENTADA — deliberate decision (module docstring lines 59–64; SUITE.md tier note; shared with Go/Ruby ports). Proof: `test_ts_implicit_init_lifecycle_at_construction` (xfail) |
| 21 | `all_states()` includes the init state | probe P27 (node): `init:'A', transitions:[{name:'s',to:'B'}]` → allStates `['none','A','B']` — the implicit init transition none→A registers 'A' (config.ts `mapTransition` → `addState(to)`). Probe P27c: `init:'A'` alone → `['none','A']` | `Machine({'init':'A','transitions':[{'name':'s','to':'B'}]}).all_states() == ['A','B']` — the plain-string init state is now registered at construction | ✅ CORRIGIDA (D1) — was a real divergence: `__init__` only called `_add_state` for `from`/`to` names, so the init state was missing unless declared as a `from`. Fix: the string-init branch now calls `_add_state(init)`. The 'none' pseudo-state remains excluded (documented decision #20, shared with Go/Ruby). Proof: `test_all_states_includes_init_state_even_when_never_a_from` (now a positive parity test; probe re-run 2026-12-28: P27 `['none','A','B']`, P27b `['none','A','B']`, P27c `['none','A']`). |
| 22 | `transitions()` ordering / duplicates | probe P30 (node): declaration order `['zeta','alpha','mid']`, NOT sorted; probe P58: event in both state map and wildcard appears twice `['eat','eat']` | sorted + deduplicated (`set`) | ⚠️ DIVERGÊNCIA DOCUMENTADA (parcial) — contract README mandates "sorted"; Python follows the contract, TS follows neither. Duplicate case: Python dedups (safer); TS evidence recorded in `test_ts_transitions_lists_wildcard_duplicate` (xfail) |
| 23 | `fire()` return value | probes P31b/P34/P12b (node): fire propagates the LAST observer's return value (42→42, 0→0); only `false` halts | always `True`/`False` (bool) | ⚠️ DIVERGÊNCIA DOCUMENTADA (parcial) — contract README says fire returns true/false; Python follows the contract. TS propagation of arbitrary values is an undocumented quirk. Proof: `test_fire_returns_bool_not_last_observer_value` |
| 24 | Lifecycle context shape | probe P22/P53 (node): keys `{transition, from, to, fsm, event}`; `ctx.event` MUTATES to the queue step name per hook (onTransition saw event='onTransition'); extra user args spread after ctx | `{event, from, to, transition}`, event constant = event fired, no `fsm` key, single ctx argument | ⚠️ DIVERGÊNCIA DOCUMENTADA — contract README: "{event, from, to, transition} (event/transition = the event being fired)". The TS core actually contradicts its own contract README (event = step name). Python follows the contract. Proof: `test_lifecycle_context_matches_contract_shape` |
| 25 | Pending transitions / `onPendingTransition` | jsm lines 216–217, 442: firing while an async transition is in flight throws; `can()` returns false while pending (probe P37) | no pending concept — synchronous engine only | ➖ NÃO APLICÁVEL — async lifecycle is contract-excluded (SUITE.md tier 3, "the contract is synchronous"); a synchronous Python engine has no in-flight window |
| 26 | `observeUnchangedState` option | jsm lines 207–211 + transitions.test.ts line 169: option forces enter/leave steps on no-ops | not implemented | ➖ NÃO APLICÁVEL — TS options-object API surface; the spec-driven contract (machine.schema.json) has no such option; no Python test or fixture exercises it |
| 27 | Reserved transition names rejected | config.ts RESERVED_NAMES + security.test.ts: 'state','can','is','constructor'… throw /reserved/ | no check | ➖ NÃO APLICÁVEL — JS-specific (names become instance methods / Object.prototype keys). SUITE.md: "where the language has the concept". Python events are strings passed to `fire()`, never attributes. |
| 28 | Prototype-pollution guards (`__proto__` etc.) | null-prototype maps (config.ts lines 44–46), mixin skips `__proto__`, security.test.ts | plain dicts/sets; `__proto__` is an ordinary key in Python | ➖ NÃO APLICÁVEL — JavaScript-specific (SUITE.md tier 3). Python has no Object.prototype. |
| 29 | Empty machine (`new StateMachine()`) | empty.test.ts: state 'none', allStates ['none'] | `Machine({})` raises ValueError ("init state is required") | ⚠️ DIVERGÊNCIA DOCUMENTADA — same family as #20 (explicit init required); TS's implicit 'none' fallback is part of the implicit-init behaviour Python deliberately drops. |
| 30 | `can()` never throws even when a conditional `to` throws | jsm lines 75–100: try/catch around conditional probe | no conditional `to` in the spec language | ➖ NÃO APLICÁVEL — conditional destinations are TS-only (excluded, see below). Python `can()` cannot throw for the same reason (pure map lookup). |

## Exclusions (justified)

Per `contracts/SUITE.md` (tier 3 "TypeScript-only") and the mission brief:

| Excluded feature | Justification |
|---|---|
| **factory / apply** (`StateMachine(obj, opts)`, `.apply()`, class inheritance, bug-174/185) | TypeScript object-mixin API surface. The Python port is spec-driven (`Machine(spec)`); SUITE.md tier 2 maps factory to "builder functions or composition", which the constructor already is. No spec-level behaviour is lost. |
| **plugins** (history, visualize, guards-as-plugin, `plugin.hook`) | Add-on system on top of the machine; SUITE.md tier 3. The guards plugin's veto semantics ARE the lifecycle halt mechanism (#11–#13), which is at parity. |
| **async lifecycle / promises / pending** | Contract v2 is synchronous-only (contracts/README.md "Out of contract scope"). The TS pending flag exists solely to serialize async observers; with no async hooks the Python engine has no observable pending state (#25). |
| **dynamic `observe()` attachment** | TS `observe(event, fn)` / `observe(obj)` mutates the live observer list with cache invalidation (jsm lines 294–325). Python has `observe(hook_id, hook)` with the same *registration* semantics but no cache to invalidate; TS-only cache/invalidation complexity is not portable. Hook *firing* order is at parity (#10–#14). |
| **conditional `to` (function destinations)** | `to` as a function is a TS config option (jsm `seek` line 147); the language-neutral schema (`spec/machine.schema.json`) declares `to` as a string with minLength 1. Not expressible in the contract language. |
| **`goto`** | TS-only dynamic-dispatch escape hatch (goto.test.ts); SUITE.md tier 2: "skipped when the language has no dynamic dispatch". Python events are strings; no method dispatch to jump to. |
| **`defineMachine` typed API, methods-as-dynamic-attributes, `fsm.transition()` method generation** | TypeScript method-generation surface (app.ts lines 99–103). The spec-driven `fire(event)` covers the same behaviour idiomatically (SUITE.md tier 1 note in test_suite.py docstring). |
| **`data` as function / mixin into instance** | TS mixes data onto the instance (probe P21); contract v2 explicitly allows "instance properties, a map, or a dictionary" — Python uses the dict form (#17). |
| **JS security specifics** (reserved names, prototype pollution) | #27–#28 above. |

## Divergences found by this audit (summary)

1. **✅ CORRIGIDA — `all_states()` omitia o estado inicial** quando ele nunca
   é declarado como `from` (#21, D1). Evidência: probe TS P27 dá
   `['none','A','B']`; Python dava `['B']` com `state == 'A'`. Causa raiz:
   `Machine.__init__` só chamava `_add_state` para nomes `from`/`to`.
   **Correção**: o ramo de init string agora registra o estado inicial
   (`_add_state(init)`), paridade com TS (`mapTransition` chama
   `addState(to)`; `configureInitTransition` usa `mapTransition` para init
   string). O pseudo-estado 'none' continua de fora (decisão documentada
   #20, compartilhada com Go/Ruby). Teste:
   `test_all_states_includes_init_state_even_when_never_a_from` passou de
   `xfail` a teste de paridade positivo.
2. **⚠️ DOCUMENTED — implicit init lifecycle** (#20, #29): deliberate, stated
   in the module docstring and SUITE.md; parity shared with Go/Ruby ports.
3. **⚠️ PARTIAL — `transitions()` order/duplicates, `fire()` return value,
   lifecycle context shape** (#22–#24): in each case the TS core deviates
   from (or is silent about) the shared contract README, and Python follows
   the contract. TS behaviour recorded verbatim in the xfail/parity tests so
   the difference is visible on both sides; no side changed.
4. ~~**⚠️ PARTIAL — `is()` array form** (#19)~~ **CORRIGIDA**: `is_state`
   now accepts `Union[str, List[str]]` with membership semantics (probes:
   `is(['A','B'])`=True, `is(['Z'])`=False, `is([])`=False).

## Test evidence

- `python/tests/test_parity.py`: **26 proof tests** — 24 passing (parity
  proven, including the fixed D1/#21), 2 `xfail` (divergences #20 and #22
  with both-sides evidence).
- Full suite in Docker (`docker compose -f python/docker-compose.yml up
  --build --abort-on-container-exit --force-recreate`, built with
  `DOCKER_BUILDKIT=0` due to a sandbox restriction on the buildx activity
  file): **70 passed, 3 xfailed, exit code 0** (47 pre-existing + 26 parity −
  parametrisations accounted by pytest; see run log).
- TS probes: 30+ `node -e` observations against `ts/dist/cjs/index.js`
  (probes P1–P59), reproducible with the commands embedded in test comments.
