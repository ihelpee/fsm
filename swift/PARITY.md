# PARITY.md — Auditoria de paridade Swift ↔ TypeScript (core de referência)

**Data:** 2026-12-29 · **Auditado por:** parity-swift (auditor de paridade)
**Escopo:** `swift/Sources/IhelpeeFsm/Machine.swift` + `swift/Tests/IhelpeeFsmTests/`
contra `ts/src/` (jsm.ts, config/config.ts, app/app.ts, util/camelize.ts) e `ts/test/`.

**Método:** cada comportamento foi sondado no core TS com node (`cd ts && node -e`
contra `dist/cjs`) e o mesmo comportamento foi asserido na engine Swift via
`swift/Tests/IhelpeeFsmTests/ParityTests.swift` (arquivo novo, só de teste).
A suíte foi rodada via Docker:
`docker compose -f swift/docker-compose.yml up --build --abort-on-container-exit --force-recreate`
(obrigatório: a máquina local só tem Command Line Tools, sem XCTest).

**Resultado da rodada:** 73 testes, 0 falhas — ContractTests (10) + SuiteTests (31)
+ **ParityTests (32: 22 de prova de paridade + 10 de divergência documentada)**.

> **Correção pós-auditoria (2026-12-29):** a linha #26 (`allStates` sem `'*'`)
> foi corrigida na engine Swift — ver evidência dos probes P1/P2 abaixo. A
> entrada passou de "divergência documentada" para "corrigida".

## Veredito geral

**PARIDADE FUNCIONAL PROVA DA SUPERFÍCIE CONTRACT-V2 + SUÍTE TIER 1.**
A engine Swift cobre corretamente todos os comportamentos observáveis do core TS
que pertencem ao contrato v2 (resolução de transição, can/cannot/fire, fila de
lifecycle de 12 posições, halt antes/depois da mudança de estado, wildcards,
no-op, camelização de hook ids, data read-only, introspecção, pseudo-estado
`none`, init implícito/custom) e à suíte canônica tier 1.

As divergências encontradas são **todas superficiais ou intencionais** (API
TypeScript-only, ausência de dispatch dinâmico, decisão de ordenação já
documentada em contracts/SUITE.md). Nenhuma divergência de semântica de
máquina de estados foi encontrada. Detalhes e evidências abaixo.

## Tabela comportamento → TS → Swift → veredito

Legenda: ✅ PARIDADE · ⚠️ DIVERGÊNCIA (com evidência) · ➖ NÃO APLICÁVEL (justificada)

| # | Comportamento | TS (evidence) | Swift | Veredito |
|---|---------------|---------------|-------|----------|
| 1 | Resolução de transição: mapping state-specific vence wildcard | `config.transitionFor`: `map[state][t] \|\| map['*'][t]` (config.ts:224-227) | `fire`: `map[state]?[event] ?? wildcard[event]` (Machine.swift:234) | ✅ PARIDADE — `testParityTransitionFromPseudoStateWithoutInit`, SuiteTests wildcards |
| 2 | `can`/`cannot` nunca lançam; evento desconhecido → false | jsm.ts:75-110 (try/catch na sonda de `to` function); errors.test.ts | `can`: lookup puro, sem throw (Machine.swift:215-221) | ✅ PARIDADE — SuiteTests.testCanAndCannot (`can("jibber")` false) |
| 3 | `fire` inválido: **throw** (não false) e estado inalterado | jsm.ts:213-214 `onInvalidTransition` → Exception "transition is invalid in current state"; errors.test.ts | `fire` lança `InvalidTransition(event, fromState)`; estado intacto (Machine.swift:234-236) | ✅ PARIDADE — `testParityInvalidFireThrowsAndLeavesStateUnchanged` |
| 4 | Veto (hook retorna `false`) → `fire` retorna `false`, hooks seguintes não rodam | jsm.ts:411-413 `endTransit(false)` | `runSlot` retorna false no primeiro `false` (Machine.swift:344-346) | ✅ PARIDADE — `testParityHookRegistrationOrderAndHalt`, fixtures halted |
| 5 | Halt **antes** da mudança de estado → estado inalterado | jsm.ts:232-245 (doTransit no meio da fila) | mudança de estado no passo 6; veto em slots 1-5 → estado antigo (Machine.swift:296-315) | ✅ PARIDADE — SuiteTests.testLifecycleEventsAreCancelable (9 casos) |
| 6 | Halt **depois** da mudança de estado → estado JÁ mudou, fire=false | node: veto onEnterState → `fsm.step()===false`, `state==='complete'` | idem (Machine.swift:312-315 antes dos slots 7-12) | ✅ PARIDADE — `testParityHaltAfterStateChangeThenNextTransitionWorks`, SuiteTests.testHaltAfterStateChangeKeepsNewState |
| 7 | Fila de lifecycle: 12 posições na ordem do contrato v2 | jsm.ts:232-245 (onBeforeTransition, onBefore[T], onLeaveState, onLeave[From], on[T], doTransit, onEnterState, onEnter[To], on[To], onAfterTransition, onAfter[T], on[T]) | `runLifecycle` slots idênticos (Machine.swift:292-334) | ✅ PARIDADE — fixtures lifecycle.json (11 ids na ordem), SuiteTests.testLifecycleEventsOccurInCorrectOrder |
| 8 | No-op (from == to): enter/leave nunca disparam | jsm.ts:206-211 `changed = from !== to` | `changed = from != to` (Machine.swift:294) | ✅ PARIDADE — SuiteTests.testNoopTransitionDoesNotTriggerEnterLeaveLifecycle |
| 9 | `from: '*'` permite transição de qualquer estado | config.ts:207-209 (from array ou wildcard) | `wildcard[name] = to` (Machine.swift:161-162) | ✅ PARIDADE — SuiteTests.testWildcardFromAllowsTransitionFromAnyState |
| 10 | `from` ausente → wildcard | config.ts:209 `[transition.from \|\| wildcard]` | `fromSpec ?? "*"` (Machine.swift:142) | ✅ PARIDADE — SuiteTests.testMissingFromAllowsTransitionFromAnyState |
| 11 | `to` ausente → no-op (resolve para o estado atual) | node: `{name:'stay',from:'A'}` → `stay()===true`, estado 'A'; config.ts:210 `to \|\| wildcard` + jsm.ts:149-150 | `to ?? "*"` e `declared == "*" ? state : declared` (Machine.swift:137, 239) | ✅ PARIDADE — `testParityMissingToIsNoop`, `testParityDoubleWildcardWithMissingTo` |
| 12 | Transições do mesmo nome a partir de vários estados | config.ts:212-214 (mapTransition por estado) | loop `for from in froms` (Machine.swift:159-166) | ✅ PARIDADE — `testParitySameNameDeclaredFromMultipleStates`, SuiteTests.testMultipleTransitionsWithSameName |
| 13 | Camelização de hook ids (`camelizePrepended`): `do-with-dash`→`onBeforeDoWithDash`, `GO`→`onBeforeGo`, `SECOND_STATE`→`onEnterSecondState` | camelize.ts:6-33; node probes confirmam `go-`→`onBeforeGo`, `a__b`→`onBeforeAB` | `camelize`/`camelizePrepended` idênticos (Machine.swift:488-510) | ✅ PARIDADE — `testParityCamelizeEdgeCases`, `testParityStateNameCamelizationKeepsVerbatimState`, SuiteTests |
| 14 | Nomes de evento preservados verbatim na introspecção | node: allTransitions lista `do-with-dash` etc. verbatim | `allTransitions()` retorna nomes crus (Machine.swift:266-269) | ✅ PARIDADE — `testParityEventNamesVerbatimInIntrospection` |
| 15 | Estado final verbatim (camelização só afeta ids de hook) | node: state termina em `SECOND_STATE` | `state = to` sem camelizar (Machine.swift:314) | ✅ PARIDADE — `testParityStateNameCamelizationKeepsVerbatimState` |
| 16 | Init implícito: construção dispara transição `init` de `none` para `spec.init` | app.ts:105-106 + config.ts:154-157; node: log `[onSolid, onInit]` | `runLifecycle(event:"init", from:"none", to:init)` (Machine.swift:190-194) | ✅ PARIDADE — `testParityPlainInitFiresImplicitInitLifecycle`, SuiteTests.testLifecycleEventsUsingShortcutNames |
| 17 | Init custom (objeto `{name,from,to}`): transição real na construção, lifecycle completo | config.ts:159-161; node: estado 'A' com `{name:'boot',to:'A'}` | `InitForm.custom` + `runLifecycle` (Machine.swift:177-189) | ✅ PARIDADE — `testParityCustomInitTransitionFullLifecycleAndListing`, SuiteTests.testCustomInitTransition |
| 18 | Init custom sem `from` → pseudo-estado `none` | config.ts mixin com defaults `{name:'init',from:'none'}`; node: allStates inclui 'none' | `initFrom ?? pseudoInitState` (Machine.swift:110-111) | ✅ PARIDADE — SuiteTests.testCustomInitTransitionWithDefaultFrom |
| 19 | Init custom com `from: '*'` registrado no mapa wildcard | config.ts:132 `map[from][name]` com from='*' | `wildcard[name] = to` (Machine.swift:184-185) | ✅ PARIDADE — `testParityCustomInitFromWildcard` |
| 20 | Init ausente → máquina em `none`, init inativo, nenhum hook na construção | config.ts:163-167 (defaults.init sem `active`); node: log vazio, estado 'none' | branch `.absent`: `break`, sem lifecycle (Machine.swift:195-198) | ✅ PARIDADE — `testParityAbsentInitFiresNoLifecycle` |
| 21 | Init objeto sem `to` → **rejeitado** | node: `init:{name:'boot'}` sem transição 'boot' → THROW "transition is invalid in current state" na construção | `SpecError.missingInit` na construção (Machine.swift:107-109) | ⚠️ DIVERGÊNCIA (surface) — ambos rejeitam; TS lança Exception de transição inválida, Swift lança SpecError. `testDivergenceInitObjectWithoutToIsRejected` |
| 22 | Init objeto sem `to` mas com transição explícita do mesmo nome | node: `init:{name:'boot'}` + `{name:'boot',from:'none',to:'A'}` → máquina em 'A' (a transição init resolve pelo mapping) | Swift rejeita (SpecError.missingInit) sem consultar transições explícitas | ⚠️ DIVERGÊNCIA — forma não expressável na linguagem de spec Swift; fora do schema v2 (init é string). `testDivergenceInitObjectWithoutToIgnoresExplicitTransition` |
| 23 | Init objeto só com `from` (sem `to`) | node: THROW na construção | Swift: SpecError.missingInit | ⚠️ DIVERGÊNCIA (surface, mesmo padrão da #21) — `testDivergenceInitObjectWithFromOnlyIsRejected` |
| 24 | `to` como função (destino condicional, goto) | jsm.ts:147-148 `to.apply`; goto.test.ts; node: init com `to:()=> 'A'` → 'A' | linguagem de spec só aceita strings; não-String rejeitado | ➖ NÃO APLICÁVEL — contract v2 é spec-driven (strings); SUITE.md tier 3. `testDivergenceInitFunctionDestinationNotApplicable` |
| 25 | `data`: objeto misturado na máquina, **mutável**; função aceita | config.ts:170-178; node: `fsm.v = 99` muta; `data: function(...args)` recebe args do construtor | `let data: [String: Any]` snapshot somente-leitura; só dicionário (Machine.swift:68, 119) | ⚠️ DIVERGÊNCIA (parcial) — leitura parity (contract v2: "readable"); mutabilidade e data-função não existem em Swift. `testDivergenceDataIsImmutableSnapshotInSwift` |
| 26 | `allStates()`: ordem de registro, **sem** `'*'` | node: `['none','green','yellow','red','done']` | ordenado, **sem `'*'`** (Machine.swift:122-126, loop de transições) | ✅ CORRIGIDA — probes P1/P2 (node contra ts/dist/cjs): P1 `{init:'A',transitions:[{name:'noop',from:'A',to:'*'}]}` → TS `["none","A"]`; P2 `{init:'A',transitions:[{name:'any',from:'*',to:'B'}]}` → TS `["none","A","B"]` — o TS nunca lista `'*'`. Engine Swift corrigida (não insere mais `'*'` em knownStates); `'*'` continua chave do mapa de transições. `testParityAllStatesExcludesWildcard` |
| 27 | `allTransitions()`: ordem de registro, **inclui `init`** implícito | node: `['init','go']` com init string | ordenado, só eventos declarados (Machine.swift:266-269) | ⚠️ DIVERGÊNCIA (documentada) — decisão registrada em SuiteTests.testAllTransitions; parity quando init é custom (transição declarada). `testDivergenceAllTransitionsOmitsImplicitInit`, `testParityCustomInitTransitionIsDeclared` |
| 28 | `transitions()`: state-specific + wildcard | config.ts:234-237 (concatenação, ordem de registro) | união + **sorted** (Machine.swift:255-258) | ✅ PARIDADE (conteúdo) — contrato v2 exige "sorted"; mesmo conjunto. `testParityTransitionsContentMatchesTSSemantics` |
| 29 | `is(target)`: igualdade de estado; TS aceita também array | jsm.ts:48-52 | `is(_ target: String)` (Machine.swift:211-213) | ✅ PARIDADE (string) — array é API TS-only (SUITE.md tier 3); decisão registrada em SuiteTests.testIs |
| 30 | Estado protegido contra escrita direta | app.ts:113 setter lança "use transitions to change state" | `private(set)` — compilador proíbe (Machine.swift:65) | ✅ PARIDADE (garantia mais forte) — `testParityStateIsWriteProtected` |
| 31 | Hook que lança: exceção propaga (issue #17), pending limpo (#171) | jsm.ts:394-399 failTransit; node: após throw, próxima transição funciona | erro propaga por `fire`; sem latch de pending (Machine.swift:340-350) | ✅ PARIDADE — `testParityThrowingHookDoesNotPoisonTheMachine`, SuiteTests.testHookErrorPropagates |
| 32 | Contexto do lifecycle `{event, transition, from, to}` + estado atual observável | jsm.ts:223-229 LifecycleContext; lifecycle.test.ts logger (`current`) | `Lifecycle` struct (Machine.swift:36-48); estado atual via `machine.state` no momento do hook | ✅ PARIDADE — `testParityLifecycleContextFieldsAndCurrentState` |
| 33 | Filtragem de callbacks por lista de eventos (`'*'` = qualquer) | ts/test/contract.test.ts runner + fixtures | `callbackFilter`/`fires` (Machine.swift:356-359) | ✅ PARIDADE — `testParityCallbacksEventFiltering`, fixtures |
| 34 | Nomes reservados de transição rejeitados (`state`, `is`, …) | config.ts:20-24, 96-97; node: THROW 'transition name "state" is reserved' | aceitos — sem dispatch dinâmico não há shadowing de membros | ⚠️ DIVERGÊNCIA (intencional) — SUITE.md tier 1: "where the language has the concept"; Swift não tem o conceito. `testDivergenceReservedTransitionNamesAccepted` |
| 35 | Handler de transição inválida customizável (`methods.onInvalidTransition` retorna valor) | errors.test.ts; node: `fsm.step2() === 'custom error'` | sem ponto de customização; sempre lança | ➖ NÃO APLICÁVEL — contract v2 exige "raises an error"; API TS-only. `testDivergenceNoCustomInvalidTransitionHandler` |
| 36 | `observeUnchangedState: true` dispara enter/leave em no-op | node: log com onLeaveState/onEnterState repetidos | opção não existe; fila fixa do contrato v2 | ➖ NÃO APLICÁVEL — option TS-only (SUITE.md tier 3). `testDivergenceNoObserveUnchangedStateOption` |
| 37 | Pending/async: `isPending()`, can=false durante async, throw "still in progress" | jsm.ts:58, 76-77, 216-217, 442-444; node probe confirmado | engine síncrona, sem conceito de pending | ➖ NÃO APLICÁVEL — contract v2 síncrono (SUITE.md tier 3). `testDivergenceNoPendingConceptInSynchronousEngine` |
| 38 | `observe()` dinâmico: validação de args, ordem de registro, forma objeto | jsm.ts:294-316; node: ordem de registro respeitada, validações com Exception | `observe(hookID:hook:)` idiomático, ordem de registro por id | ✅ PARIDADE (semântica de ordem/halt) — validação de tipos é JS-only; SuiteTests.testHaltWithMultipleHooksOnSameId + `testParityHookRegistrationOrderAndHalt` |
| 39 | factory/apply, plugins (history/visualize/guards), defineMachine, prototype-pollution | app.ts factory; src/plugins/*; define.ts | fora do escopo da engine | ➖ NÃO APLICÁVEL — SUITE.md tier 3 explícito |
| 40 | Issue #12: fire retorna true/false (parte síncrona) | issues.test.ts; node: `init()===true`, `cancelled()===false` | idem | ✅ PARIDADE — SuiteTests.testIssue12FireReturnValues |
| 41 | Issue #64: double wildcard não muda estado | issues.test.ts; node: `{name:'step',from:'*'}` → 'none' | idem | ✅ PARIDADE — SuiteTests.testIssue64DoubleWildcardDoesNotChangeState + `testParityDoubleWildcardWithMissingTo` |
| 42 | Issue #19: contexto `this` por instância (factory) | issues.test.ts | sem factory; cada Machine é independente | ➖ NÃO APLICÁVEL — mecanismo factory TS-only; equivalência estrutural (instâncias independentes) vale |

## Resumo das exceções (com justificativa)

**Divergências reais (nenhuma de semântica de FSM):**

1. **Superfície de erro do init malformado** (#21-23): TS lança Exception de
   transição inválida em tempo de construção; Swift lança `SpecError.missingInit`.
   Ambos rejeitam; a forma `{name}` sem `to` com transição explícita do mesmo
   nome (#22) não é expressável na linguagem de spec Swift (o schema v2 exige
   `init` string). Risco baixo: spec malformada é rejeitada nas duas pontas.
2. **`data` imutável** (#25): contract v2 só exige leitura ("readable from the
   machine"); mutabilidade e `data`-como-função são API TS. Decisão de design
   Swift (`let`). Risco baixo para contrato; limita portabilidade de padrões
   que mutam data em hooks.
3. **Ordenação/composição de `allTransitions`** (#27): decisão já documentada
   nos testes existentes (Swift omite `init` implícito). Conteúdo parity como
   conjunto; ordem é determinística em vez de registro. A divergência de
   `allStates` (#26, inclusão indevida de `'*'`) foi **corrigida** — evidência
   dos probes P1/P2 na linha #26 da tabela.
4. **Nomes reservados aceitos** (#34): sem dispatch dinâmico, o conceito de
   "reserved name" não existe em Swift — SUITE.md tier 1 conditioned.

**Não aplicáveis (tier 3 do SUITE.md, todas justificadas):** destinos
condicionais (`to` function/goto), `observeUnchangedState`, pending/async,
handler custom de transição inválida, factory/apply, plugins, defineMachine,
`is(array)`, prototype pollution.

## Testes de prova

`swift/Tests/IhelpeeFsmTests/ParityTests.swift`: **32 testes**
(22 `testParity*` provando igualdade, 10 `testDivergence*` fixando divergências
com evidência TS nos comentários). Cada teste carrega no doc comment a
evidência do lado TS (probe node) e do lado Swift. Os testes de divergência
asserem o comportamento ATUAL da engine e falham barulhento se a engine for
corrigida — propósito deliberado da auditoria (não corrigir, documentar).

## Como reproduzir

```bash
cd /Volumes/dev/ihelpee/fsm-core
# lado TS (evidência): node probes contra ts/dist/cjs (ver doc comments em ParityTests.swift)
cd ts && node -e "const S=require('./dist/cjs/index.js'); ..."
# lado Swift (obrigatório via Docker — política da missão):
cd .. && DOCKER_BUILDKIT=0 docker compose -f swift/docker-compose.yml up --build \
  --abort-on-container-exit --force-recreate
# esperado: Executed 73 tests, with 0 failures
```
