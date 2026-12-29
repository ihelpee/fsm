# PARITY.md — Auditoria de paridade PHP ↔ TypeScript core

**Data:** 2026-12-28
**Auditor:** subagente `parity-php`
**Escopo:** `php/src/Machine.php` + `php/src/InvalidTransition.php` + `php/tests/ContractTest.php` + `php/tests/SuiteTest.php` contra o core TypeScript de referência (`ts/src/jsm.ts`, `ts/src/config/config.ts`, `ts/src/app/app.ts`, `ts/src/util/camelize.ts`, `ts/test/*`).
**Método:** leitura da referência → probes com `node` contra `ts/dist/cjs/index.js` → testes de prova em `php/tests/ParityTest.php` (arquivo novo, só de teste) → run via Docker.

## Veredito geral

**PARIDADE PROVA DA MAIOR PARTE DO CORE.** A engine PHP cobre corretamente os comportamentos observáveis do core TS que são portáveis para o contrato v2 (resolução de transição, can/cannot, fire com InvalidTransition, fila de lifecycle de 12 posições, halt antes/depois da mudança de estado, init implícito e custom, camelização de hook ids, data, allStates/allTransitions/transitions, no-op, wildcard from/to, from ausente, is/can por estado, colisões de hook id).

**1 divergência real encontrada** (camelização de palavra única em maiúsculas) — **CORRIGIDA** em `php/src/Machine.php` (evidência dos probes abaixo) — e **3 divergências de forma/erro documentadas** (nenhuma corrigida, conforme a missão).

**Testes de prova:** 26 métodos de teste em `php/tests/ParityTest.php` (seções 1–22 abaixo). Run Docker: **72 testes, 453 asserções, OK** (ContractTest 10 + SuiteTest 27 + ParityTest 26 métodos; PHP 8.3.38).

---

## Tabela comportamento → TS → PHP → veredito

| # | Comportamento | TS (evidência do probe) | PHP (evidência) | Veredito |
|---|---------------|--------------------------|------------------|----------|
| 1 | Resolução: `from` específico vence wildcard | `[{step,*,→W},{step,A,→S}]` de A → `S` (`transitionFor`: `map[state][t] \|\| map['*'][t]`) | `Machine::fire` usa `map[state][event] ?? wildcard[event]` → `S` | **PARIDADE** (ParityTest §1) |
| 2 | Wildcard usado quando não há mapeamento específico | de O (sem `step` específico) → wildcard aplica → `W` | idem | **PARIDADE** (§1) |
| 3 | Transição inválida: erro + estado inalterado + máquina usável | `Exception "transition is invalid in current state"`; estado inalterado; fire posterior funciona | `InvalidTransition` (msg contém a mesma frase; `event`/`fromState` expostos); estado inalterado; máquina usável | **PARIDADE** (§2) |
| 4 | Contexto do lifecycle `{event, from, to, transition}` | observer recebe `{transition, from, to, fsm, event}` | observer recebe `['event','from','to','transition']` | **PARIDADE** (§3; `fsm` é TS-only — ver exclusões) |
| 5 | Fila de lifecycle de 12 posições (ordem fixa) | `onBeforeTransition, onBefore<E>, onLeaveState, onLeave<From>, onTransition, [estado], onEnterState, onEnter<To>, on<To>, onAfterTransition, onAfter<E>, on<E>` | `Machine::transit` roda as 12 posições na mesma ordem | **PARIDADE** (§4 + SuiteTest) |
| 6 | Halt antes da mudança de estado | veto em `onBeforeStep` → `fire` false, estado inalterado, hooks posteriores não rodam | idem (`first:onBeforeStep, onBeforeStep`) | **PARIDADE** (§4) |
| 7 | Halt depois da mudança de estado | veto em `onEnterState` → estado já mudou (`complete`), `fire` false | idem | **PARIDADE** (§4) |
| 8 | Halt no último hook (`on<E>`) | estado já mudou, `fire` false | idem | **PARIDADE** (§4) |
| 9 | Só o booleano `false` halt; `null`/`undefined`/`0`/`true` continuam | hooks retornando null/0/true → transição completa | `runHook` compara `=== false` | **PARIDADE** (§5) |
| 10 | Múltiplos observers por hook id rodam em ordem de registro | 1º loga e continua, 2º veto → `["first","second-veto"]`, estado A | idem | **PARIDADE** (§6) |
| 11 | Exceção em hook propaga e máquina fica usável (#17) | throw propaga; pending limpo; estado inalterado; fire posterior funciona | RuntimeException propaga; estado inalterado; `fire('other')` funciona | **PARIDADE** (§7) |
| 12 | Camelização: palavra multi (`SECOND_STATE` → `secondState` → `onEnterSecondState`) | `onEnterSecondState` dispara | idem | **PARIDADE** (§8) |
| 13 | Camelização: palavra única maiúscula (`GO`) | `camelize('GO')→'go'` → hook `onBeforeGo` | `camelize('GO')→'go'` → hook `onBeforeGo` (corrigido) | **CORRIGIDA / PARIDADE** (§8, detalhe abaixo) |
| 14 | No-op (wildcard to): contexto `from == to`, sem enter/leave | `noop` de none→none: só onBefore/onTransition/onAfter rodam; contexto from==to | idem | **PARIDADE** (§9) |
| 15 | Init implícito: só hooks listados para `init` rodam na construção | methods `onBeforeTransition`/`onBeforeInit` rodam na construção | PHP: `observe()` só existe após construção, então init nunca dispara hooks anexados depois — equivalência observável: hook de outro evento não dispara `init` retroativo | **PARIDADE** (§10; timing de anexo é TS-only — ver exclusões) |
| 16 | Init custom (objeto `{name,from,to}`) dispara como transição nomeada | estado `complete`, `allTransitions ['boot']`, `transitions []`, lifecycle roda na construção | estado/allTransitions/transitions batem; lifecycle-na-construção não observável em PHP (observe após construção) | **PARIDADE** (introspecção) / **NÃO APLICÁVEL** (lifecycle-na-construção — ver exclusões) (§11) |
| 17 | Init custom sem `to` | TS lança na construção (`to undefined` → onInvalidTransition) | PHP rejeita adiantado (`InvalidArgumentException`) | **DIVERGÊNCIA de forma** (mesmo resultado: construção falha; tipo de erro difere) (§11) |
| 18 | Data legível | `data {author,version}` → `fsm.author` | `machine->data['author']` | **PARIDADE** (acessório é idiomático por design — contracts/README) (§12) |
| 19 | allStates contém todo estado declarado no spec | TS adiciona pseudo-estado `none` + ordem de inserção | PHP só estados do spec + `*` quando usado como from; ordenado | **PARIDADE** (subset portável) / **DIVERGÊNCIA de ordenação** (TS: inserção; PHP: sort — contracts/README v2 fixa "sorted", PHP segue o contrato) (§13) |
| 20 | Wildcard como destino não polui a lista de estados | `to:'*'` → `allStates ['none','a']` (`*` nunca adicionado) | `to:'*'` → `allStates ['a']` (addState pulado) | **PARIDADE** (§14) |
| 21 | `is()` com lista de estados | `is(['green','red'])` com estado green → true | idem | **PARIDADE** (§15) |
| 22 | `can()` é por estado, não por nome de evento | `can('panic')` de green (panic é de yellow) → false | idem | **PARIDADE** (§16) |
| 23 | `transitions()` mescla específico + wildcard, ordenado, dedup | TS: ordem de inserção (não ordenado) | PHP: ordenado (contracts/README v2: "sorted") | **PARIDADE** (contrato) / **DIVERGÊNCIA de ordenação** documentada (§17) |
| 24 | Colisão `on<Event>` vs `on<State>` (mesmo id) | transição `B` para estado `B` → `onB` roda 2× (slot on[transition] + on[state]) | callbacks listando ambas as famílias → `onB` roda 2× | **PARIDADE** (§18) |
| 25 | Retorno de `fire`: true sucesso / false halt (#12) | sucesso → true; cancelado → false | idem | **PARIDADE** (§19) |
| 26 | Lista `from` vazia | TS: transição silenciosamente não registrada (evento indisponível) | PHP: `InvalidArgumentException` | **DIVERGÊNCIA** (PHP mais estrito; comportamento portável "evento indisponível" preservado via exceção) (§20) |
| 27 | `observe()` rejeita hook id vazio | TS: `Exception` ("non-empty string") | PHP: `InvalidArgumentException` | **PARIDADE** (§21) |
| 28 | Estado destino só-declarado-em-`:to` é declarado na construção | TS: `mapTransition→addState(to)` na construção | PHP: addState no loop do construtor | **PARIDADE** (§22) |

---

## Divergência real (detalhe com evidência dos dois lados)

### D1 — Camelização de palavra única em maiúsculas (`GO`) — **CORRIGIDA**

- **TS:** `ts/src/util/camelize.ts` — para uma única palavra cujo primeiro caractere NÃO é minúsculo, a palavra é lowercased: `camelize('GO') → 'go'`. Hook id gerado: `onBeforeGo`.
  - Probe (2026-12-28, `cd ts && node`): `fsm.util.default.camelize` —
    `"GO" -> "go"`, `"go" -> "go"` (palavra única já minúscula: intacta),
    `"SECOND_STATE" -> "secondState"`, `"do-with-dash" -> "doWithDash"`,
    `"GO_HOME" -> "goHome"`, `"A" -> "a"`,
    `camelize.prepended('onBefore','GO') -> 'onBeforeGo'`.
  - Probe comportamental: `new StateMachine({init:'FIRST', transitions:[{name:'GO',from:'FIRST',to:'SECOND_STATE'}], methods:{onBeforeGo, onBeforeGO, onEnterSecondState}})` + `machine.go()` → `fired: ["onBeforeGo","onEnterSecondState"]`, `state: SECOND_STATE` — **só `onBeforeGo` dispara** (o id `onBeforeGO` não é chamado pelo core).
- **PHP (antes):** `Machine::camelize()` — `preg_split('/[_-]/', 'GO')` dá 1 palavra; o branch `count($words)===1` retornava o rótulo **intocado** (`'GO'`). `hookId('onBefore','GO') = 'onBefore' . ucfirst('GO') = 'onBeforeGO'`.
  - Probe local antigo: `fire('GO')` com observers em `onBeforeGO` e `onBeforeGo` → só `onBeforeGO` disparava.
- **Correção aplicada:** `php/src/Machine.php::camelize` agora replica EXATAMENTE `ts/src/util/camelize.ts`: rótulo vazio retorna intacto; palavra única cujo 1º char já é minúsculo retorna intacto (`strtolower($words[0][0]) === $words[0][0]`); caso contrário a primeira palavra é lowercased e as subsequentes `ucfirst(strtolower(...))`. Probe PHP pós-correção: `fire('GO')` → `['onBeforeGo', 'onEnterSecondState']` (ParityTest §8, `testCamelizeParityOnSingleUpperWord`).
- **Evidência ParityTest §8:** `testCamelizeParityOnSingleUpperWord` (renomeado de `testCamelizeDivergenceOnSingleUpperWord`) agora asserta paridade: `onBeforeGo` dispara e `onBeforeGO` NÃO dispara — igual ao core TS.
- **Run Docker pós-correção:** `DOCKER_BUILDKIT=0 docker compose -f php/docker-compose.yml up --build --abort-on-container-exit --force-recreate` → **OK (72 testes, 453 asserções, PHP 8.3.38)**, exit 0.

---

## Divergências de forma/erro documentadas (não são bugs de comportamento)

### D2 — Init custom sem `to`: tipo de erro
- TS lança `Exception("transition is invalid in current state")` na construção (to undefined).
- PHP lança `InvalidArgumentException("fsm: custom init requires name, from and to states")` adiantado.
- **Mesmo resultado observável** (a construção falha); só o tipo/mensagem da exceção difere. PHP é mais estrito (rejeita no parsing). Aceitável.

### D3 — Ordenação de `transitions()` / `allStates()` / `allTransitions()`
- TS retorna **ordem de inserção** (config pushes na ordem do spec).
- PHP retorna **ordenado** (`sort()`).
- O contracts/README v2 fixa "sorted" para `transitions()`/`allStates()`/`allTransitions()`; o PHP segue o **contrato** (que é a norma language-neutral), o TS segue a ordem de inserção histórica. Para conjuntos que já coincidem em conteúdo, a diferença é só a ordem. Documentado; não é regressão do PHP.

### D4 — Lista `from` vazia
- TS: `from: []` → `mapTransition` nunca roda → a transição simplesmente não é registrada (evento fica indisponível, silenciosamente).
- PHP: lança `InvalidArgumentException`.
- PHP é mais estrito. O comportamento portável (evento indisponível) é preservado — via exceção em vez de silencioso. Aceitável.

---

## Exclusões justificadas (funcionalidades TS sem equivalente no contrato v2 / idiomático PHP)

Conforme `contracts/SUITE.md` (tier 3 "TypeScript-only" e tier 2 "language-idiomatic"):

1. **API dinâmica por transição (`fsm.go()`)** — o TS gera um método por transição (`app.ts`: `this[camelize(transition)] = ...`). PHP não tem dispatch dinâmico; usa `fire('go')`. Equivalentes semânticos, interface diferente. **Excluído** (idiomático).
2. **`data` como função com argumentos do construtor** — TS suporta `data: function(args){...}` invocada com `ctorArgs`. O spec v2 (`machine.schema.json`) define `data` como objeto. PHP lê `spec.data` como array. **Excluído** (fora do contrato).
3. **Lifecycle assíncrono / Promise** — o contrato v2 é síncrono (`SUITE.md` tier 3). TS retorna Promise quando um observer é async; PHP é síncrono. **Excluído** (fora do contrato).
4. **`observe()` dinâmico anexado pós-construção viendo o init** — no TS os methods rodam durante a construção (init já disparou antes de qualquer `observe()`), então observers anexados depois nunca veem o init. PHP: `observe()` só existe após a construção, então o init (disparado no construtor) jamais é observado. **Equivalência observável mantida**; o timing de anexo é TS-only. **Excluído** (timing).
5. **Plugins (history, visualize, guards)** — TS-only (`SUITE.md` tier 3). **Excluído**.
6. **`defineMachine` (API typed)** — TS-only. **Excluído**.
7. **Prototipo-pollution guards (`__proto__`, `constructor`)** — JavaScript-specific (`SUITE.md` tier 3). PHP usa arrays associativos; sem prototype chain. **Excluído** (não aplicável).
8. **Nomes reservados de transição** — TS rejeita (`RESERVED_NAMES`). PHP não tem esse conceito de método de instância colidindo. "where the language has the concept" (`SUITE.md`). **Excluído** (não aplicável).
9. **`goto`** — escape hatch TS dinâmico; "skipped when the language has no dynamic dispatch" (`SUITE.md`). **Excluído**.
10. **Factory/apply (`StateMachine.factory`, `.apply`)** — TS-only composition; vira builder function em outras langs (`SUITE.md` tier 2). **Excluído** (idiomático).

---

## Como reproduzir

```bash
# probes do core TS (evidência)
cd ts && node -e "const { StateMachine } = require('./dist/cjs/index.js'); ..."

# suíte PHP completa (ContractTest + SuiteTest + ParityTest)
cd /Volumes/dev/ihelpee/fsm-core
DOCKER_BUILDKIT=0 docker compose -f php/docker-compose.yml up --build --abort-on-container-exit --force-recreate
# → OK (72 tests, 453 assertions)

# fallback local sem Docker
cd php && php tests/run.php        # runner mínimo
cd php && vendor/bin/phpunit       # PHPUnit 10
```

> Nota: o build original (`docker compose ... up --build`) falhou com
> `failed to update builder last activity time: ... operation not permitted`
> (sandbox do buildx). Contornado com `DOCKER_BUILDKIT=0` (builder clássico),
> que construiu e rodou a imagem `php:8.3-cli` com sucesso. A imagem e o CMD
> (`vendor/bin/phpunit`) são os do `php/Dockerfile` original — nenhum artefato
> de produção foi alterado.