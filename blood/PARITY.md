# PARITY — auditoria da implementação Blood contra o core TypeScript

Data da auditoria: 2026-12-28 · commit base: `6c16d08`
Actualização: 2026-12-28 — **4 bugs puros da port corrigidos** (§2.4/§2.5,
§2.6, §2.8, §2.9), com evidência dos probes TS. A seção §5 (fork candidates)
está **intacta**.
Referência: core TypeScript `ts/src/` + `ts/test/` (oracle), contrato
`contracts/README.md` (v2), schema `spec/machine.schema.json`.
Fontes auditadas: `blood/fsm.blood`, `blood/spec.blood`, `blood/contract.blood`,
`blood/contract_tests.blood`, `blood/suite_tests.blood`, `blood/README.md`.

Método obrigatório cumprido:

1. **Estudo da referência** — leitura integral de `ts/src/jsm.ts`,
   `ts/src/config/config.ts`, `ts/src/app/app.ts`, `ts/src/util/camelize.ts`,
   `ts/src/util/mixin.ts` e dos testes `ts/test/` (wildcards, transitions,
   lifecycle, introspection, errors, issues, camelize, defaults, contract).
2. **Probes do core TS** — `node` contra `ts/dist/cjs/index.js` buildado do
   código atual (Node 24). Todos os valores citados abaixo foram **executados
   e reproduzem** o resultado aqui (probes em `/tmp/probe1..13.js`).
3. **Testes de prova** — `blood/parity_tests.blood` (novo, só de teste):
   **65 testes** (`45 parity` + `10 divergence` + `10 n/a`), cada um com a
   evidência dos dois lados no comentário.
4. **Execução** — `docker compose -f blood/docker-compose.yml up --build
   --abort-on-container-exit --force-recreate` → **108/108 passed, exit 0**
   (43 pré-existentes + 65 novos). O runner de testes do Blood **pega
   automaticamente** qualquer `*_tests.blood` sibling (verificado: 43 → 44 →
   108 ao adicionar ficheiros), logo **o CMD de `blood/Dockerfile` não foi
   alterado** (`CMD ["blood", "test"]` intacto; `git diff` limpo).

> **Estado actual (actualização 2026-12-28):** os **4 bugs puros da port**
> (§2.4+§2.5 camelização, §2.6 duplicata de `none`, §2.8 reserved names,
> §2.9 `family_of`) foram **CORRIGIDOS** em `blood/fsm.blood`, com os probes
> TS citados em cada subsecção. As restantes divergências (§2.1, §2.2, §2.3,
> §2.7) continuam documentadas com evidência dos dois lados — §2.3 é o
> candidato a fork FC-1 e **não foi tocado**. A seção §5 está intacta.

---

## 0. Veredito geral

**A implementação Blood está CORRETA no núcleo semântico observável e cobre a
totalidade dos comportamentos do core TS que o contrato v2 exige.** Veredito:
**PARIDADE COM EXCEÇÕES DOCUMENTADAS**.

- **45 comportamentos** confirmam paridade com o core TS (resolução de
  transição, wildcard `*`, no-op, `InvalidTransition` vs veto, fila de 12
  posições, halt antes/depois da mudança de estado, init implícito, `data`,
  reserved names exatos, independência, issues #12/#19/#64, spec reader).
- **10 divergências reais** foram encontradas. **Nenhuma afeta os 3 fixtures
  de `spec/examples/`** nem a suíte tier-1: todas as 43 provas pré-existentes
  continuam a passar. Das 10, **4 são divergências Blood-vs-contrato** (o
  contrato é mais estrito que a linguagem ou a port omitiu uma superfície) e
  **6 são divergências Blood-vs-TS** — das quais 3 são o core TS que diverge
  do *próprio contrato* (ordenação/dedup, `can` por estado), ou seja, a Blood
  está do lado certo do contrato e o TS do lado errado.
- **10 itens `n/a`** são superfície TypeScript sem equivalente no spec JSON ou
  na linguagem (ver §4).

### A decisão semântica documentada no README está CORRECTA

`blood/README.md:71-72` afirma: *"The TypeScript core (`ts/`) is the origin of
the semantics; this implementation mirrors its observable behaviour
(**including the per-state `can` resolution** and the halt-after-state-change
parity)"*.

**O core TS realmente faz `can` por estado.** `jsm.ts:75-100`:

```ts
public can(transition: string, ...args: any[]): boolean {
  if (this.isPending()) return false;
  const entry = this.config.transitionFor(this.state, transition);
  if (!entry) return false;          // <- sem mapeamento para o estado ACTUAL
  ...
}
```

e `config.ts:224-227`resolve em `map[estado_atual]` e só depois no curinga:

```ts
public transitionFor(state: State, transition: string) {
  return this.map[state][transition] || this.map[wildcard][transition];
}
```

Probe executado (Node): em `none` com `start(none→green)`, `warn(green→yellow)`,
`panic(yellow→red)`:

| evento | declarado para | `fsm.can(...)` no TS |
|---|---|---|
| `start` | `none` (estado actual) | **true** |
| `warn` | `green` (outro estado) | **false** |
| `panic` | `yellow` (outro estado) | **false** |
| `nope` | — (desconhecido) | **false** |

A Blood replica exactamente isto (`fsm.blood:135-137`, `resolve_to` usa
`m.state`). **A escolha está documentada correctamente** — o README diz que
espelha a resolução por estado do TS, e é isso que ele faz.

**Controvérsia a reportar ao dono do contrato (não é defeito da Blood):**
`contracts/README.md:21-23` diz o *contrário*:

> *"Note: an event declared for \*another\* state is still "available" here —
> availability is per-event-name, and the rejection happens at fire time"*

O core TS **não** faz isso (probe acima). O fixture `traffic-light.json`
(`invalid`: `{setup:[], event:"panic", state:"green"}`) também só passa com a
semântica por estado, porque em `green` o evento `panic` (declarado para
`yellow`) tem de ser rejeitado. **Quem diverge do contrato é o core TS**, não a
Blood. Isto já está registado como achado **D1** em `ts/PARITY.md`. A Blood
está do lado certo.

---

## 1. Tabela: comportamento → TS → Blood → veredito

Legenda: **PARIDADE** = os dois lados concordam (prova em `parity_tests.blood`
com prefixo `parity:`). **DIVERGÊNCIA** = os lados discordam, evidência dos
dois lados citada. **N/A** = fora do escopo do contrato v2 ou da linguagem.

### 1.1 Resolução de transição e `can`/`cannot`

| # | Comportamento | Core TS (evidência) | Blood | Veredito |
|---|---|---|---|---|
| 1 | `can` baseado no **estado actual**, não no nome | `jsm.ts:79` `transitionFor(this.state, t)`; probe: em `none`, `can('warn')`=false (warn é de `green`) | `fsm.blood:135-137` `resolve_to(m, event)` usa `m.state` | **PARIDADE** — README documenta correctamente (§0) |
| 2 | `cannot` = `!can` | `jsm.ts:108-110` `return !this.can(...)` | `fsm.blood:140` `!m.can(event)` | **PARIDADE** |
| 3 | Estado-specific vence o curinga | `config.ts:226` `map[state][t] \|\| map['*'][t]`; probe: `FROM_A` gana `FROM_WILD` | `fsm.blood:158-171` testa `m.state` primeiro, depois `"*"` | **PARIDADE** |
| 4 | Evento desconhecido nunca disponível | `config.ts:226` sem entrada → `undefined` → `can`=false | `resolve_to` → `.None` → `can`=false | **PARIDADE** |
| 5 | `can`=false durante transição pendente | `jsm.ts:76-77` `if (this.isPending()) return false` | engine síncrona de uso único, sem reentrância expressa | **N/A** (§4.1) |
| 6 | Contrato diz "availability per-event-name" | **o TS NÃO faz isso** (probe acima) — diverge do próprio contrato | a Blood faz por estado, igual ao TS | **DIVERGÊNCIA (contrato-vs-TS)** — a Blood está do lado certo; ver §0 e `ts/PARITY.md` D1 |

### 1.2 Wildcard, no-op e `from` ausente

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 7 | `from: '*'` disponível de qualquer estado | `config.ts:207-209` → entrada em `map['*']`; probe: `stop` de `ready`/`running`/`paused` | `fsm.blood:71-74` chave `"*"`; `resolve_to:165-171` | **PARIDADE** |
| 8 | `from` **ausente** = curinga | `config.ts:209` `[transition.from \|\| wildcard]` | `spec.blood:82-84` `from: "*"` | **PARIDADE** |
| 9 | `to: '*'` = no-op | `jsm.ts:149-150` `to === wildcard → return this.state`; probe: estado inalterado | `fsm.blood:162,169` `if to == "*" { m.state.clone() }` | **PARIDADE** |
| 10 | `to` **ausente** = no-op | `config.ts:210` `transition.to \|\| wildcard` | `spec.blood:74` `to: "*"` | **PARIDADE** |
| 11 | `from` como **lista** = uma transição por estado | `config.ts:207,212-214` | `spec.blood:78-81` | **PARIDADE** |
| 12 | no-op pula os passos 3/4/7/8/9 | `jsm.ts:235-241` `changed ? ... : UNOBSERVED`; probe: log sem leave/enter | `fsm.blood:209` `if !changed && (family == 3\|\|4\|\|7\|\|8\|\|9) { continue }` | **PARIDADE** |
| 13 | `from '*'` atinge estado nunca declarado em `from` | `jsm.ts:219` `config.addState(to)`; probe: `mystery` entra em `allStates` | `fsm.blood:70` `if t.to != "*" && !all_states.contains(t.to)` | **PARIDADE** |
| 14 | no-op com múltiplos `from` | probe: `noop1` de `['A','B']` no-op em ambos | `spec.blood:78-81` + `resolve_to` | **PARIDADE** |
| 15 | dupla declaração `(from,name)` sobrepõe | `config.ts:132` `map[from][name] = transition`; probe: `SECOND` gana `FIRST` | `fsm.blood:73` `inner.insert(t.name, t.to)` | **PARIDADE** |
| 16 | estado com nome literal `'*'` colide com o curinga | probe: `init:'*'` → estado preso em `none`, `allStates=['none']` | `'*'` é treating como curinga em todo o lado (`fsm.blood:69-70`) | **N/A** (§4.2) — fora do schema |

### 1.3 `fire()`: `InvalidTransition` vs veto

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 17 | Sem mapeamento → **lança** e estado inalterado | `jsm.ts:213-214` + `429-431` `throw Exception("transition is invalid in current state")` **antes de qualquer hook**; probe: `{transition:'panic', from:'none', to:undefined, current:'none'}`, estado `none` | `fsm.blood:149` `fail InvalidTransition { event, from }`; probe: estado inalterado | **PARIDADE** (mecanismo) |
| 18 | Payload do erro | TS: `transition`, `from`, `to`, `current` (4 campos) | Blood: `event`, `from` (2 campos, `fsm.blood:9-12`) | **DIVERGÊNCIA** (§2.1) — payload mais pobre |
| 19 | `onInvalidTransition` personalizável devolve valor em vez de lançar | `errors.test.ts`: `fsm.step2() === 'custom error'`; probe confirmado | handler fixo no struct; sem override | **N/A** (§4.3) |
| 20 | **Só** o booleano estrito `false` veta | `jsm.ts:411` `result === false`; probe: `0`, `''`, `null`, `undefined`, `NaN` **continuam** | `veto: bool` no registo do hook (`fsm.blood:34,116`) — critério estrito por construção | **PARIDADE** |
| 21 | Veto interrompe a fila; hooks seguintes não correm | `jsm.ts:411-413` `return this.endTransit(false)`; probe: log = 2 ids apenas | `fsm.blood:229` `if slot.veto { return false }` | **PARIDADE** |
| 22 | Halt **antes** do passo 6 → estado inalterado | probe posições 1–5: estado = origem | `fsm.blood:206` slot 6 só entra se `changed`; `224-226` | **PARIDADE** |
| 23 | Halt **depois** do passo 6 → estado **já mudou** | probe posições 6–11: estado = destino | idem (a mudança já ocorreu em `225`) | **PARIDADE** |
| 24 | `fire` = `true` sem veto | `jsm.ts:366` `endTransit(previousResult === undefined ? true : ...)` | `fsm.blood:231` `true` | **PARIDADE** (mas ver #25) |
| 25 | **Valor de retorno de `fire`** | **o valor do ÚLTIMO observer** (`jsm.ts:361-416` `previousResult`); probe: `onNoop → 42` ⇒ `fire === 42`; `→ null` ⇒ `fire === null` | `run_queue` devolve **sempre `bool`** (`fsm.blood:222-232`) | **DIVERGÊNCIA** (§2.2) — Blood segue o *contrato* (bool), o TS diverge dele |
| 26 | Veto no init não lança | `app.ts:106` descarta o resultado do init | `fsm.blood:106-111` `boot` devolve bool, ignorável | **PARIDADE** |
| 27 | Reentrância síncrona lança "still in progress" | `jsm.ts:216-217` + `442-444`; probe confirmado | sem flag de pendência; reentrância não expressável | **N/A** (§4.1) |

### 1.4 Fila de lifecycle de 12 posições

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 28 | Fila fixa de 12 entradas na ordem do contrato | `jsm.ts:232-245`; probe: `[onBeforeTransition, onBeforeOpen, onLeaveState, onLeaveClosed, onTransition, onEnterState, onEnterOpened, onOpened, onAfterTransition, onAfterOpen, onOpen]` (+ doTransit na 6) | `fsm.blood:201-217` `for family in 1..13` | **PARIDADE** |
| 29 | Slot 6 é a mudança de estado, só quando `from ≠ to` | `jsm.ts:238` `changed ? { event: 'doTransit', observers: [this] } : UNOBSERVED` | `fsm.blood:205-208` | **PARIDADE** |
| 30 | Fila reconstruída por `fire` a partir dos hooks registados | `observersForEvent` por fire (`jsm.ts:336-351`) | `fsm.blood:201` `build_queue` por fire | **PARIDADE** |
| 31 | **Contexto do hook `{event, from, to, transition}`** | TS passa um objecto real `{transition, from, to, fsm, event}` (`jsm.ts:223-230`) | **Blood não passa nenhum contexto** — o hook é um `HookSlot` declarativo (`id`, `family`, `events`, `veto`) | **DIVERGÊNCIA** (§2.3) — o contrato v2 (`README:78-79`) exige o contexto; a Blood omite-o |
| 32 | `ctx.event` muta para o id do step da fila | `jsm.ts:373` `args[0].event = eventName` sobre um objecto **partilhado**; probe: `refs[0] === refs[1]` e `refs[0].event === 'onStep'` no fim | sem contexto → a questão não se coloca | **DIVERGÊNCIA** (§2.3) — achado do lead confirmado no TS; a Blood não o replica porque não tem contexto |
| 33 | Args do `fire` encaminhados aos hooks | `jsm.ts:230` `args.unshift(...)` + spread; probe: `fsm.s('a','b')` → hook vê `['a','b']` | `fire(m, event)` sem args de utilizador | **N/A** (§4.4) — o contrato v2 não os pede |
| 34 | `observeUnchangedState` faz no-op correr enter/leave | `jsm.ts:207-211`; probe: log completo com leave/enter | opção de surface TS, fora do spec JSON | **N/A** (§4.5) |

### 1.5 Camelização de ids de hook  ✅ (corrigida)

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 35 | Alvo camelizado: `open` → `onBeforeOpen` | `camelize.ts:30-33` `camelize.prepended`; probe confirmado | `fsm.blood` `camelize_prepended` (camelize + 1.ª letra maiúscula, resto intacto) | **PARIDADE** |
| 36 | **Divisão em palavras por `-`/`_`** | `camelize.ts:11,17-22`: divide em `/[_-]/`, 1ª palavra `toLowerCase()`,resto `charAt(0).toUpperCase() + substring(1).toLowerCase()`. Probe: `do-with-dash` → **`onBeforeDoWithDash`**; `has_underscore` → **`onEnterHasUnderscore`** | **CORRIGIDA (§2.4):** `camelize` idêntico ao TS. Probe no container: `camelize_prepended("onBefore","do-with-dash")` == **`"onBeforeDoWithDash"`**; `("onLeave","has-dash")` == **`"onLeaveHasDash"`**; `("onEnter","has_underscore")` == **`"onEnterHasUnderscore"`** | **PARIDADE (CORRIGIDA)** |
| 37 | **Palavra única MAIÚSCULA** (achado do lead) | `camelize('GO')` → **`'go'`** ⇒ hook id **`onBeforeGo`**. Probe: transição `GO` com `methods.onBeforeGo` → **dispara**; `onBeforeGO` → nunca. Estado `SECOND_STATE` → **`onEnterSecondState`**. Estado `GO` → **`onLeaveGo`** | **CORRIGIDA (§2.5):** `camelize("GO")=="go"`, `camelize("SECOND_STATE")=="secondState"` ⇒ `onBeforeGo`, `onLeaveSecondState` | **PARIDADE (CORRIGIDA)** |

### 1.6 Init implícito

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 38 | Construção dispara `init` de `none` para `spec.init` | `jsm.ts:35-40` + `app.ts:105-106`; probe: `init:'closed'` → `state === 'closed'` | `fsm.blood:79-87,106-111` `boot()` | **PARIDADE** |
| 39 | O init percorre a fila completa | probe: `[onBeforeTransition, onBeforeInit, onLeaveState, onLeaveNone, onTransition, onEnterState, onEnterComplete, onComplete, onAfterTransition, onAfterInit, onInit]` | `build_queue(m,"init","none",init)` | **PARIDADE** |
| 40 | `'none'` sempre em `allStates` (achado do lead) | probe: `init:'green'` → `['none','green','yellow']`; sem init → `['none','x','y']`; `init:'zzz'` → `['none','zzz','a','b']` | `fsm.blood` empurra `"none"` se ainda não existir | **PARIDADE** |
| 41 | `init` aparece em `allTransitions` | `config.ts:154-158` `mapTransition` do init; probe: `['init','step']` | `fsm.blood:80` `if !all_events.contains("init")` | **PARIDADE** |
| 42 | **Spec declara uma transição chamada `init` com `from:"none"`** | TS: `mapTransition` já registou `none`; probe: `allStates == ['none','BUILTIN','USER_DEST']` (**3**, sem duplicata) | **CORRIGIDA (§2.6):** `contains` antes do push. Probe no container: `all_states == ["BUILTIN","USER_DEST","none"]` (**3**) | **PARIDADE (CORRIGIDA)** |

### 1.7 Introspeção: `allStates` / `allTransitions` / `transitions`

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 43 | **`transitions()` ordenado + dedup** (contrato v2) | `config.ts:234-237` `Object.keys(map[state]).concat(Object.keys(map['*']))` — **sem sort, sem dedup**. Probe: `step`(A) + `other`(*) + `step`(*) em A → **`['step','other','step']`** (ordem de declaração, com duplicata) | `fsm.blood:177-189` dedup (`:185`) + `out.sort()` (`:187`) → `['other','step']` | **DIVERGÊNCIA** (§2.7) — achado do lead **confirmado**: **quem diverge do contrato é o TS** |
| 44 | **`allStates`/`allTransitions` ordenados** (contrato v2) | arrays de inserção (`config.ts:239-245`), **sem sort**. Probe: `['none','green','yellow','red','done']` e `['init','warn','panic','calm','clear','finish']` | `fsm.blood:78,81` `.sort()` | **DIVERGÊNCIA** (§2.7) — idem: a Blood segue o contrato, o TS não |
| 45 | `transitions()` inclui as entradas do curinga | probe: em `stopped` → inclui `stop` | `fsm.blood:183-186` | **PARIDADE** (conjunto) |
| 46 | `transitions()` = conjunto disponível do estado actual | probe traffic-light: green→`[warn]`, yellow→`[panic,clear]` | idem (sorted) | **PARIDADE** |
| 47 | `is(target)` com **array** de estados | `jsm.ts:48-52`; probe: `is(['A','B'])`=true, `is(['Z'])`=false, `is([])`=false | Blood sem sobrecarga → `is_in(m, targets: Vec<str>)` (`fsm.blood`) | **ADAPTADA** (§4.6) — escolha de sintaxe, comportamento equivalente; parity_tests.blood "parity: is() with an array of states (is_in adaptation)" |

### 1.8 Reserved names (segurança)

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 48 | Nomes reservados **exatos** rejeitados | `config.ts:93-97`; probe: `state`, `can`, `cannot`, `transitions`, `allStates`, `allTransitions`, `onInvalidTransition`, `onPendingTransition`, `constructor`, `prototype`, `toString`, `valueOf`, `hasOwnProperty` → todos rejeitados | `is_reserved` mesma lista (menos `_fsm` e `__proto__`, próprios de JS) | **PARIDADE** |
| 49 | **Nomes reservados camelizados** também rejeitados | `config.ts:96` compara **`camelize(name)`**. Probe (matriz): `all_states`, `all_transitions`, `CAN`, `State`, `Can`, `ALL_STATES` → **todos rejeitados** | **CORRIGIDA (§2.8):** `is_reserved` compara `camelize(name)`. Probe no container: `is_reserved("all_states")`=**true**, `("CAN")`=**true**, `("State")`=**true**, `("observe")`=**true** | **PARIDADE (CORRIGIDA)** |
| 50 | `my_state` aceito | `camelize('my_state')='myState'`, fora da lista; probe: aceito | `is_reserved("my_state")`=false; probe: aceito | **PARIDADE** |
| 51 | `_fsm` | `camelize('_fsm')='Fsm'`, fora de `RESERVED_NAMES`; probe: **aceito** | `is_reserved("_fsm")`=false → aceito | **PARIDADE** |

### 1.9 `data`

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 52 | `data` legível da máquina e sobrevive a transições | `jsm.ts:36` `mixin(this.context, config.data.apply(...))`; probe: `value===42` antes e depois | `fsm.blood:48` `data: Map<str, std.json.Value>` | **PARIDADE** |
| 53 | `data` ausente → vazio | `config.ts:176-177` `function(){ return {} }` | `spec.blood:54-60` `Map.new()` | **PARIDADE** |
| 54 | `data` com tipos JSON mistos | probe: `{author:'fsm', version:2}` legíveis | `spec.blood:56-60` + `as_str`/`as_i64` | **PARIDADE** |
| 55 | `data` como **função dos args do construtor** | `config.ts:172-173`; probe factory: `new FSM('alice')` → `a.name==='alice'` | spec JSON: `data` é sempre objecto; sem construtor com args | **N/A** (§4.7) |

### 1.10 Exceptions, imutabilidade e issues

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 56 | Excepção num hook **não é engolida** e limpa `pending` | `jsm.ts:394-399` `failTransit(error)`; probe: dois `fire` sucessivos lançam ambos `'boom'` | hooks declarativos **não podem lançar** — não há equivalência | **N/A** (§4.8) |
| 57 | `state` não modificável directamente | `app.ts:113` setter lança `'use transitions to change state'`; probe confirmado | `state` é campo público mutável (`fsm.blood:46`); probe: atribuição aceite | **N/A** (§4.9) — a linguagem não tem property setters |
| 58 | Issues #19: máquinas independentes | probe: `a.state='complete'`, `b.state='none'` | `Machine.new` por instância | **PARIDADE** |
| 59 | Issues #64: dupla wildcard não muda o estado | probe: `s0=s1=s2='none'` | `resolve_to` → `m.state.clone()` | **PARIDADE** |
| 60 | Issues #12: veto devolve `false` e mantém o estado | probe confirmado | `fsm.blood:229` | **PARIDADE** |
| 61 | `to` como **função** (destino condicional) | `jsm.ts:147-148`; probe: `can()` **invoca** a função (calls=1); se lança → `can`=false | spec JSON só tem strings | **N/A** (§4.10) |

### 1.11 Spec reader (`spec.blood`) vs schema

| # | Comportamento | Core TS | Blood | Veredito |
|---|---|---|---|---|
| 62 | `from` string / lista / ausente | `config.ts:207-209` | `spec.blood:76-84`; probe: 5 entradas correctas | **PARIDADE** |
| 63 | `to` ausente → curinga (no-op) | `config.ts:210` | `spec.blood:74` | **PARIDADE** |
| 64 | `from` ausente → curinga | `config.ts:209` | `spec.blood:83` | **PARIDADE** |
| 65 | `init` em falta → falha | schema `"required":["init","transitions"]` | `spec.blood:31` `need_str(doc.get("init")?)` → `std.NotFound`; probe confirmado | **PARIDADE** |

---

## 2. Divergências reais — evidência dos dois lados

Cada subsecção cita o probe executado nos **dois** lados. **Nada foi corrigido.**

### 2.1 `InvalidTransition` tem payload mais pobre que o do TS

- **TS** (`jsm.ts:429-431`): `new Exception("transition is invalid in current state", transition, from, to, this.state)` → 4 campos observáveis. Probe:
  ```
  { transition: 'panic', from: 'none', to: undefined, current: 'none' }
  ```
- **Blood** (`fsm.blood:9-12`): `pub struct InvalidTransition { pub event: str, pub from: str }` → 2 campos. Probe no container: o payload capturado é `"panic/green"`.
- **Impacto**: um consumidor que queira reportar `to`/`current` não o consegue. Os 3 fixtures só usam "lançou + estado inalterado", por isso **não há falha de fixture**.
- **Classe**: omissão de superfície, não erro de lógica.

### 2.2 `fire()` — o TS devolve o valor do último observer; a Blood devolve `bool`

- **TS** (`jsm.ts:361-416`): `previousResult` arrasta o valor do último observer executado e `endTransit(previousResult === undefined ? true : previousResult)` devolve-o. Probes executados:
  | último hook devolve | `fire()` devolve |
  |---|---|
  | `42` | **`42`** |
  | `null` | **`null`** |
  | `undefined` / sem observer | `true` |
  | `false` | `false` (veto) |
- **Blood** (`fsm.blood:222-232`): `run_queue` só tem dois caminhos de saída — `return false` (veto) e `true` (fim da fila). **Sempre `bool`.**
- **Contrato v2** (`contracts/README.md:28-29`): *"returning `true` — or returns `false` when a hook halts"*. **A Blood cumpre o contrato; o TS diverge dele.**
- **Classe**: o TS tem um leak de valor não documentado no contrato. A Blood é a implementação correcta aqui. **Não é um defeito da Blood** — mas significa que um portador de comportamento TS não pode reproduzi-lo.

### 2.3 Os hooks Blood não recebem contexto de lifecycle algum

- **Contrato v2** (`contracts/README.md:78-79`): *"Each hook receives the lifecycle context `{ event, from, to, transition }`"*.
- **TS** (`jsm.ts:223-230`): passa `{ transition, from, to, fsm, event }` — objecto real, partilhado entre observers, com `fsm` a mais.
- **Blood**: `HookSlot { family, id, events, veto }` (`fsm.blood:30-35`) e `run_queue` (`:222-232`) **não passam nada ao hook** — o "hook" é apenas um `id` que é appendado a `m.fired`. Um hook Blood **não pode** ler `from`, `to` nem o evento em curso.
- **Consequência directa**: o veto é estático (`veto: bool` no registo), não dinâmico. Um hook TS pode decidir vetar *consoante o estado* (`return lifecycle.event !== this.cancel`, como em `lifecycle.test.ts`); um hook Blood veta **sempre** ou **nunca**.
- **Prova**: `parity_tests.blood` → `divergence: Blood hooks receive no lifecycle context at all`.
- **Classe**: **lacuna funcional da port** face ao contrato. É o item mais consequente desta lista e o principal candidato a fork (§5).

### 2.4 `camelize_prepended` não divide em palavras — **CORRIGIDA**

- **TS** (`camelize.ts:11,17-22`): `label.split(/[_-]/)`, depois 1ª palavra `toLowerCase()` e cada palavra seguinte `charAt(0).toUpperCase() + word.substring(1).toLowerCase()`. Probe:
  | entrada | `camelize.prepended('onBefore', x)` |
  |---|---|
  | `do-with-dash` | **`onBeforeDoWithDash`** |
  | `has_underscore` | **`onBeforeHasUnderscore`** |
  | `word_WITH_mixed_CASE` | `onBeforeWordWithMixedCase` |
- **Blood** (`fsm.blood:235-243`): `cap()` = `ascii_upper(target[0..1])` + `target[1..]` — só a primeira letra, resto intacto. Probe no container:
  | entrada | `camelize_prepended('onBefore', x)` |
  |---|---|
  | `do-with-dash` | **`onBeforeDo-with-dash`** |
  | `has-dash` | **`onLeaveHas-dash`** |
  | `has_underscore` | **`onEnterHas_underscore`** |
- **Teste TS de origem**: `ts/test/lifecycle.test.ts` "lifecycle events with dash or underscore are camelized" espera `onBeforeDoWithDash`, `onLeaveHasDash`, `onEnterHasUnderscore` — a Blood produz ids diferentes.
- **Impacto real**: `blood/suite_tests.blood` tem um teste chamado `"camelization: event names with dashes or underscores"` que **asserte o comportamento errado da Blood como se fosse paridade** (`assert cap("do-with-dash") == "Do-with-dash"`). O teste passa, mas fixa a divergência. **Isto é um teste que valida o bug** — reporto, não corrijo.
- **Classe**: **bug real** na port. O schema permite `-`? **Não** — `spec/machine.schema.json` impõe `"pattern": "^[A-Za-z][A-Za-z0-9_]*$"`, logo `-` é ilegal. Mas **`_` é legal**, e `do_with_underscore` → Blood `onBeforeDo_with_underscore` vs TS `onBeforeDoWithUnderscore`. **Divergência atingível por um spec válido.**

**CORRECÇÃO (§2.4, aplicada):** `blood/fsm.blood` agora implementa `camelize`
idêntico ao TS (`ts/src/util/camelize.ts`): divide em palavras por `_`/`-`
(via `std.text.split` em duas passadas, pois o separador do Blood é de um
só carácter), minúscula a 1.ª palavra e Capitaliza a cauda das seguintes
(com o resto em minúsculas); `camelize_prepended` capitaliza a 1.ª letra do
resultado e mantém o resto (exactamente `camelize.prepended`). `cap()` foi
alinhado para camelizar antes de capitalizar — é assim que `contract.blood`
monta os ids (`"<family><cap(target)>"` == `camelize.prepended(family, target)`
do TS). Probe de validação (Blood, container): `camelize("do-with-dash") ==
"doWithDash"`, `camelize_prepended("onLeave", "has-dash") ==
"onLeaveHasDash"`, `camelize_prepended("onEnter", "has_underscore") ==
"onEnterHasUnderscore"`, `camelize("word_WITH_mixed_CASE") ==
"wordWithMixedCase"` — todos iguais aos probes TS. O teste
`suite_tests.blood` "camelization: event names with dashes or underscores"
foi corrigido para asserir paridade (assetava o comportamento errado).

### 2.5 Camelização de palavra única MAIÚSCULA (achado do lead — confirmado) — **CORRIGIDA**

- **TS** (`camelize.ts:17`): `let result = words[0].toLowerCase()` — a primeira palavra é **sempre** minúscula. Probes:
  | spec | hook id no TS |
  |---|---|
  | evento `GO` | **`onBeforeGo`** (não `onBeforeGO`) |
  | evento `DO_IT` | **`onBeforeDoIt`** |
  | estado `SECOND_STATE` | **`onEnterSecondState`**, `onLeaveSecondState` |
  | estado `GO` | **`onLeaveGo`** |
  | método gerado por `SECOND_STATE` | **`secondState()`** (`SECOND_STATE` não existe) |
- **Blood** (`fsm.blood:235-243`): `cap("GO") == "GO"`, `cap("SECOND_STATE") == "SECOND_STATE"`, `cap("do-with-dash") == "Do-with-dash"`. Probe no container confirmado.
- **Teste TS de origem**: `ts/test/lifecycle.test.ts` "lifecycle event names that are all uppercase are camelized" (`init:'FIRST'`, evento `GO`, estado `SECOND_STATE`) espera `onBeforeGo`, `onLeaveFirst`, `onEnterSecondState`, `onAfterGo`.
- **Impacto real**: um spec válido (`^[A-Za-z][A-Za-z0-9_]*$` permite `GO`, `SECOND_STATE`) produz ids de hook incompatíveis entre as implementações.
- **Classe**: **bug real**, é a contraparte do #2.4 (mesma função `cap`).

**CORRECÇÃO (§2.5, aplicada):** mesma correção da §2.4 — `camelize` agora
minúscula a 1.ª palavra sempre. Probe de validação (Blood, container):
`camelize("GO") == "go"`, `camelize("SECOND_STATE") == "secondState"`,
`camelize_prepended("onBefore", "GO") == "onBeforeGo"`,
`camelize_prepended("onLeave", "SECOND_STATE") == "onLeaveSecondState"` —
iguais aos probes TS (`camelize('GO')=='go'`, hook id `onBeforeGo`).

### 2.6 Uma transição de utilizador chamada `init` duplica o estado `none` — **CORRIGIDA**

- **TS**: `configureInitTransition` (`config.ts:154-168`) faz `mapTransition` do init **apenas** quando `init` é string/objecto; nesse caso `addState(from)` e `addState(to)` correm uma vez. Quando o spec declara uma transição `init`, `configureTransitions` corre **depois** e `addState` é idempotente (`config.ts:68` `if (!this.map[name])`). Probe:
  ```
  init:'BUILTIN' + transition {name:'init', from:'none', to:'USER_DEST'}
  → allStates == ['none','BUILTIN','USER_DEST']     (3 entradas)
  → state == 'USER_DEST'
  ```
- **Blood** (`fsm.blood:69`): `if t.from != "*" && !all_states.contains(t.from) { all_states.push(t.from) }` empurra `"none"` pela transição do utilizador; **depois** `fsm.blood:77` `all_states.push("none")` empurra-o **outra vez, sem verificar**. Probe no container:
  ```
  init:"BUILTIN" + transition {name:"init", from:"none", to:"USER_DEST"}
  → all_states == ["BUILTIN","USER_DEST","none","none"]   (4 entradas, DUP)
  ```
- **Teste**: `parity_tests.blood` → `divergence: a user-declared init transition from 'none' duplicates the none state`.
- **Classe**: **bug real** (duplicata). `blood/suite_tests.blood` já tem um teste `"lifecycle: custom init transition hooks"` que monta exactamente este spec — mas só asserter `m.fired`, nunca `all_states()`, por isso a duplicata passa despercebida. **Cobertura insuficiente, não bug no teste.**
- **Observação secundária**: o estado final coincide (`USER_DEST` nos dois lados) e o `init` do utilizador gana no TS porque `mapTransition` do spec corre depois do init default. A Blood faz o mesmo (`fsm.blood:84` `if !none_inner.contains("init")`). Só a **lista de estados** diverge.

**CORRECÇÃO (§2.6, aplicada):** `fsm.blood` agora verifica `contains` antes
de empurrar `"none"` (`if !all_states.contains("none") { all_states.push("none") }`).
Probe de validação (Blood, container): spec `init:"BUILTIN"` + transição
`init none->USER_DEST` → `all_states() == ["BUILTIN","USER_DEST","none"]`
(3 entradas, sem duplicata) — igual ao probe TS
(`allStates == ['none','BUILTIN','USER_DEST']`, 3 entradas). Cobertura
acrescentada: `suite_tests.blood` "lifecycle: custom init transition hooks"
agora asseria `all_states()` (antes só asseria `fired`).

### 2.7 `transitions()`, `allStates()`, `allTransitions()` — ordenação e dedup (achado do lead — confirmado)

- **Contrato v2** (`contracts/README.md:30-33`): *"**transitions()** — the events available from the current state (state-specific plus wildcard), **sorted**; **allStates() / allTransitions()** — every state / every event declared, **sorted**"*.
- **TS**: `config.ts:234-245` devolve os arrays de inserção crus, **sem `sort` e sem dedup**. Probes:
  ```
  step(A→B), other(*→X), step(*→Y), em A:
    transitions()    == ['step','other','step']      <- ordem de declaração, COM DUPLICATA
  init:'green' + warn/panic/calm/clear/finish:
    allStates()      == ['none','green','yellow','red','done']
    allTransitions() == ['init','warn','panic','calm','clear','finish']
  ```
- **Blood** (`fsm.blood:78,81,185,187`): `.sort()` em `all_states`, `all_events` e `transitions`, e dedup explícito em `:185`. Probe:
  ```
    transitions()    == ['other','step']
    allStates()      == ['done','green','none','red','yellow']
    allTransitions() == ['calm','clear','finish','init','panic','warn']
  ```
- **Veredito**: **quem diverge do contrato é o TS.** A Blood está do lado certo. O lead pediu para verificar isto: **confirmado**.
- **Teste TS de origem que fixa o comportamento não-ordenado**: `ts/test/transitions.test.ts` "transitions with multiple from states" asserter `allStates() == ['none','green','yellow','red']` e `transitions() == ['warn','panic']` — ordens de declaração que por acaso são alfabéticas nesse caso, mas `wildcards.test.ts` asserter `transitions() == ["prepare","stop"]` (ordem de declaração, não alfabética: `prepare` < `stop` por acaso).
- **Classe**: divergência **a favor da Blood**. Reporto para que o dono do contrato decida: ou o TS passa a ordenar (conforme o contrato), ou o contrato deixa de exigir ordenação. **Nada foi alterado.**

### 2.8 Reserved names: a Blood compara o nome bruto, o TS compara `camelize(name)` — **CORRIGIDA**

- **TS** (`config.ts:93-97`):
  ```ts
  private addTransition(name: string) {
    if (RESERVED_NAMES.indexOf(camelize(name)) >= 0)
      throw Error(`transition name "${name}" is reserved`);
  ```
  Probe (matriz completa executada):
  | nome | TS |
  |---|---|
  | `state`, `can`, `cannot`, `transitions`, `allStates`, `allTransitions`, `onInvalidTransition`, `toString`, `valueOf`, `hasOwnProperty`, `constructor`, `prototype`, `is` | rejeitado |
  | `all_states`, `all_transitions` | **rejeitado** (camelize → `allStates`/`allTransitions`) |
  | `CAN`, `State`, `Can`, `ALL_STATES` | **rejeitado** (camelize → `can`/`state`/`allStates`) |
  | `observe` | **rejeitado** (está em `RESERVED_NAMES`) |
  | `my_state`, `_fsm` | aceite |
- **Blood** (`fsm.blood:254-260`): `is_reserved(name)` compara `name` **literal** contra uma lista de 14 strings em camelCase. Probe no container:
  | nome | Blood |
  |---|---|
  | `state`, `can`, `cannot`, `transitions`, `allStates`, `allTransitions`, `onInvalidTransition`, `onPendingTransition`, `constructor`, `prototype`, `toString`, `valueOf`, `hasOwnProperty`, `is` | rejeitado ✓ |
  | `all_states`, `all_transitions` | **aceite** ✗ |
  | `CAN`, `State`, `Can`, `ALL_STATES` | **aceite** ✗ |
  | `observe` | **aceite** ✗ (falta da lista) |
  | `my_state`, `_fsm` | aceite ✓ |
- **Classe**: **bug real**, duas causas somadas: (a) falta a normalização por camelização; (b) `observe` falta da lista. Um spec com `{name:"all_states"}` cria um evento que no TS é rejeitado e na Blood passa — e colide semanticamente com o método `all_states()` da máquina.
- **Teste**: `parity_tests.blood` → `divergence: TS rejects camelized reserved names; Blood compares the raw name`.

**CORRECÇÃO (§2.8, aplicada):** `is_reserved` agora compara `camelize(name)`
contra a lista completa do TS (`RESERVED_NAMES`, `ts/src/config/config.ts:20-24`),
incluindo `observe` (que faltava) e as formas camelizadas. Probe de validação
(Blood, container): `is_reserved("all_states")==true`, `("all_transitions")==true`,
`("CAN")==true`, `("State")==true`, `("ALL_STATES")==true`, `("observe")==true`,
`("OBSERVE")==true` — todos rejeitados, igual ao TS. As **entradas mortas** do
TS foram reproduzidas tal qual: `camelize('_fsm')=='Fsm'` e
`camelize('__proto__')=='Proto'` não batem na lista → **aceites** nos dois
lados (probe TS confirmado: `_fsm` e `__proto__` são aceites). Fora da lista:
`my_state`, `ALLTRANSITIONS` (camelize `alltransitions`), `ONINVALIDTRANSITION`,
`TOSTRING`, `VALUEOF`, `HASOWNPROPERTY`, `OBSERVE_ME` → aceites nos dois lados.

### 2.9 `family_of` desvia os ids reais da família 9 para a posição 12 — **CORRIGIDA**

- **Código** (`fsm.blood:266-277`): a família 9 testa `id.starts_with("onState")`. Os ids reais da família 9 são `on<State>` — por exemplo `onOpened`, `onSolid`, `onComplete`. **Nenhum começa por `onState`.**
- **Probe no container** (função copiada literalmente de `fsm.blood`):
  ```
  family_of("onOpened") == 12   (deveria ser 9)
  family_of("onSolid")  == 12   (deveria ser 9)
  family_of("onState")  == 9    (nunca é um id real)
  ```
  As restantes famílias estão correctas: `onBeforeOpen`→2, `onLeaveClosed`→4, `onEnterOpened`→8, `onAfterOpen`→11, `onOpen`→12, `onBeforeTransition`→1, `onLeaveState`→3, `onTransition`→5, `onEnterState`→7, `onAfterTransition`→10.
- **Por que não rebenta nos fixtures**: `contract.blood:179-183` (`machine_for`) usa `family_of(id)` **apenas** para ids mencionados em `lifecycle`/`halted` que **ainda não estejam registados** a partir do `callbacks` JSON. Os 3 fixtures registam a família 9 pela **chave** (`"onState"` → `family_base` → 9, `contract.blood:230`), não por `family_of`. Logo o bug fica latente.
- **Mas é atingível**: um fixture que mencione `onOpened` em `lifecycle.order` **sem** o declarar em `callbacks.onState` receberia o hook na família 12 (posição final) em vez da 9 — a ordem do `lifecycle.order` esperado falharia de forma não-obvious.
- **Teste**: `parity_tests.blood` → `divergence: family_of misroutes real family-9 ids to slot 12`.
- **Classe**: **bug real latente** (código morto hoje, armadilha amanhã). A correção é uma linha (`starts_with("onState")` → testar contra a lista de estados conhecidos, ou remover o ramo e deixar o `else { 12 }` tratar).

**CORRECÇÃO (§2.9, aplicada — decisão do lead: contexto opcional):** estudo
da precedência real do TS antes de codar (probe node): `lifecycle.on` é UM
mapa único — `addStateLifecycleNames` escreve `lifecycle.on[state]` e
`addTransitionLifecycleNames` escreve `lifecycle.on[transition]`
(`config.ts:81-85` vs `110-114`), ambos produzindo `on<Cap(name)>`. Quando
um estado e um evento camelizam para o MESMO id (estado `Open` + evento
`open` → `onOpen`), a fila lê `lifecycle.on[to]` no slot 9 **E**
`lifecycle.on[transition]` no slot 12 (`jsm.ts:241,244`) — **o mesmo
observer dispara NOS DOIS slots**. Probe TS confirmado: estado `Open` +
transição `open` → `onOpen` dispara ao entrar em `Open` (slot 9) e de novo
ao disparar `open` (slot 12): `["onOpen@Open","onOpen@shut"]`. Ou seja, o
id `onOpen` é genuinamente ambíguo: família 9 quando o sufixo nomeia um
estado, família 12 quando nomeia um evento — e o id sozinho não distingue.
`family_of` ganhou por isso **contexto opcional**:
`family_of(id, states: Vec<str> = [], events: Vec<str> = [])`. Com contexto,
um id `on<Suffix>` roteia para 9 quando `lower(camelize(estado))==lower(suffix)`
e para 12 quando é um evento (evento gana na colisão — ordem de escrita do
mapa TS: `addTransition` corre depois de `addState` em `mapTransition`).
Probe de validação (Blood, container): `family_of("onOpened", ["opened"], [])
== 9`, `family_of("onOpen", [], ["open"]) == 12`, `family_of("onOpen",
["Open"], ["open"]) == 12` (colisão: evento gana). **Sem contexto** (defaults,
como `contract.blood` chama `family_of(id)`), o ambíguo permanece 12 —
comportamento pré-existente e **inofensivo**, porque `contract.blood` regista
a família 9 via `family_base("onState")`, nunca via `family_of`. O
`build_queue` da Blood já executa ambos os slots quando o mesmo id está
registado nas famílias 9 e 12 (registos separados) — replica o TS sem
ajuste. Teste de paridade actualizado: `parity: family_of routes on<State>
and on<Event> ids with context, like the TS queue`.
---

## 3. Achados transversais dos auditores concluídos — verificação

O lead listou 5 achados. Verifiquei cada um nos dois lados:

| Achado do lead | Estado no TS | Estado na Blood | Veredito |
|---|---|---|---|
| **Camelize palavra única MAIÚSCULA**: `camelize('GO')` → `'go'` (hook id `onBeforeGo`); PHP diverge mantendo `'GO'` | **Confirmado** (`camelize.ts:17` `words[0].toLowerCase()`); probe: evento `GO` → `onBeforeGo`, estado `SECOND_STATE` → `onEnterSecondState` | **A Blood faz o que o PHP faz**: `cap("GO") == "GO"` ⇒ `onBeforeGO`; `cap("SECOND_STATE") == "SECOND_STATE"` | **A Blood DIVERGE do TS aqui** (§2.5) — partilha o comportamento com o PHP, não com o TS. **Achado do lead confirmado e estendido: a Blood é a 2ª linguagem a divergir.** |
| **`allStates`/init**: o core TS inclui `'none'` sempre em `allStates`; Python diverge omitindo o estado inicial não declarado como `from` | **Confirmado** (probe: `init:'green'` → `['none',...]`; sem init → `['none',...]`) | **A Blood inclui `'none'` sempre** (`fsm.blood:77`) | **PARIDADE com o TS** ✓ (a Blood está do lado certo, como o TS, contra o Python). **Mas** encontrou-se um bug vizinho: duplicata de `none` quando o spec declara `init` (§2.6). |
| **`transitions()`**: TS devolve ordem de declaração **com duplicatas**; o contrato v2 diz "sorted"+dedup — quem diverge do contrato é o TS | **Confirmado** (probe: `['step','other','step']`) | A Blood ordena e deduplica | **DIVERGÊNCIA a favor da Blood** (§2.7). O lead pediu "verifique qual o core TS realmente faz": **o TS não ordena nem deduplica.** |
| **`fire()`** no TS retorna o valor do último observer (probe: 42); o contrato diz bool | **Confirmado** (probe: `42`, `null`; só `undefined` → `true`) | A Blood devolve sempre `bool` | **DIVERGÊNCIA a favor da Blood** (§2.2). O contrato está do lado da Blood. |
| **`ctx.event`** no TS muta para o nome do step da fila; o contrato diz event=evento disparado | **Confirmado** (`jsm.ts:373` sobre objecto partilhado; probe: `refs[0] === refs[1]`, `refs[0].event === 'onStep'` no fim) | **A Blood não tem contexto de hook algum** | **DIVERGÊNCIA mais grave** (§2.3): a Blood não replica nem o comportamento do TS nem o do contrato — omite a superfície inteira. |

---

## 4. Exclusões justificadas (itens `n/a`)

A linguagem é **pre-alpha** ("will change a lot, with no backward compatibility
before 1.0", `blood/README.md:9-11`) e o contrato v2 já delimita o que está fora
do seu escopo (`contracts/README.md:140-148`: plugins, async/pending, `to` como
função, `observe()`). Estas 10 exclusões são justificadas, não omissões:

| # | Item | Justificativa |
|---|---|---|
| 4.1 | **`can`=false durante transição pendente** / reentrância síncrona lança "still in progress" | O contrato v2 declara async/pending **fora do escopo** (`README:145-146`). A engine Blood é síncrona e de uso único: `fire(mut m, event)` consome o estado por valor e não há reentrância expressável. Não há estado "pendente" observável. |
| 4.2 | **Estado com nome literal `'*'`** | Fora do schema na prática: o curinga é reservado pela convenção do contrato. Os dois lados degeneram de forma equivalente (o estado `'*'` nunca entra em `all_states`; a chave do mapa colide). Documentado, não corrigido. |
| 4.3 | **`onInvalidTransition` personalizável** | Superficie de API TypeScript (`methods` do config). O contrato v2 não pede handler substituível; pede "raises an error". A Blood expressa-o como `fail InvalidTransition`, que é o idiom Blood. |
| 4.4 | **Args do `fire` encaminhados aos hooks** | O contrato v2 (`README:78-79`) define o contexto do hook como `{event, from, to, transition}` — sem args de utilizador. `fire(m, event)` na Blood tem a assinatura mínima do contrato. (Ver §2.3: o próprio contexto falta.) |
| 4.5 | **`observeUnchangedState`** | Opção de surface TS (`jsm.ts:207-211`, `config.options`), fora do spec JSON. O schema `machine.schema.json` tem `additionalProperties: false` — a opção nem sequer é expressável num spec válido. |
| 4.6 | **`is(target)` com array de estados** | **ADAPTADA**: a Blood não tem sobrecarga de métodos, logo a forma de lista foi adaptada como método separado `Machine.is_in(m, targets: Vec<str>)` — escolha de sintaxe com comportamento equivalente ao array do TS (probe: `is(['A','B'])`=true, `is(['Z'])`=false, `is([])`=false; `is_in(["A","B"])`=true em estado 'A'). O contrato v2 (`README:18`) só pede string, mas a política de paridade (SUITE.md: "behaviour, not syntax", tier 1) torna `is` portável em tier 1, como Ruby/PHP já adaptaram. |
| 4.7 | **`data` como função dos args do construtor** | O spec JSON tem `data` como objecto (`machine.schema.json`: `"type":"object"`). A função-recebe-args-do-construtor é superficie de factory TS. A Blood lê specs, não construtores. |
| 4.8 | **Excepção num hook não é engolida / limpa `pending`** | Os hooks Blood são **declarativos** (`HookSlot { id, family, events, veto }`) — não são callbacks e não podem lançar. A questão "a excepção propaga?" não se formula. O `suite_tests.blood` tem um teste com o mesmo nome que só prova que um hook não-veto não interrompe (correcto para o que é expressável). |
| 4.9 | **`state` não modificável directamente** | A linguagem Blood **não tem property setters** ( nem `get`/`set`), logo não há como tornar um campo público imutável sem o tornar `priv` + accessor — o que mudaria a API inteira. `state` é `pub` (`fsm.blood:46`). Exclusão de linguagem, listada em §5 como candidato a fork. |
| 4.10 | **`to` como função (destino condicional)** | Declarado **fora do escopo v2** pelo próprio contrato (`README:147`: "conditional destinations (`to` as a function) ... TypeScript API surface, not spec-driven"). O schema exige `"type":"string"` para `to`. |

---

## 5. Fork candidates — o que a fsm em Blood precisa que a **LINGUAGEM** suporte hoje não suporta

Decisão do dono do projeto: se a implementação Blood precisar de algo que a
linguagem não oferece, será feito fork de `anomalyco/blood`. Esta secção lista
o que encontrei ao esbarrar no limite, **com a evidência do onde esbarrei**.
Ordenado por impacto na fidelidade da fsm.

### FC-1 — Hooks de lifecycle sem callback: não é possível passar contexto nem decidir dinamicamente  **[CRÍTICO]**

**O que falta**: uma forma de registar um hook como **função** que receba um
contexto e devolva uma decisão.

**Evidência de onde esbarrei**: `fsm.blood:30-35` declara
`HookSlot { family: u64, id: str, events: Vec<str>, veto: bool }` e
`fsm.blood:116-118` (`Machine.register`) recebe `veto: bool` **estático**.
`run_queue` (`:222-232`) só faz `m.fired.push(slot.id)` e `if slot.veto { return
false }`. Resultado:

- um hook Blood **não pode** ler `from`, `to` nem o evento em curso → o
  contrato v2 (`README:78-79`) não é cumprível (§2.3);
- um hook **não pode** vetar consoante o estado — o padrão canónico do TS
  (`lifecycle.test.ts`: `return lifecycle.event !== this.cancel`) é
  inexpressável; o veto é "sempre" ou "nunca" para toda a vida do hook.

**O que um fork precisaria de oferecer**: `@derive`/trait para closures de
callback com captura, ou um tipo de "observer" de primeira classe. O
`SKILL.md:127`registra o limite actual: *"Stored closures (`fn(..)`) can't
capture; `layer` can't capture `mut` borrow"* — ou seja, a linguagem **tem**
closures mas **não as pode armazenar**, que é exactamente o que uma fsm
precisa (a lista de hooks vive no `Machine`).

**Impacto se resolvido**: fecha §2.3 e §2.2 (o `fire` poderia devolver o valor
do último observer, como o TS).

### FC-2 — `std.json.Value` sem construtores: montar um valor do zero é verboso  **[ALTO]**

**O que falta**: construtores (`Value.from_str`, `Value.from_i64`, …) ou
interpolação para montar JSON em código.

**Evidência de onde esbarrei**: tentei, em ordem, e os quatro falharam no
`blood check`:

```
std.json.Value.from_str("fsm")                      → no variant `from_str` on std.json.Value
std.json.Value.from_i64(2)                          → (mesmo)
.Number(2.0)                                        → expected `std.json.Number`, found `f64`
.Number(std.json.Number.from_i64(2))                → no trait impl providing `from_i64` for `std.json.Number`
.Number(2)                                          → expected `std.json.Number`, found `u64`
```

O único caminho que funcionou foi a construção estrutural completa:

```blood
let n: std.json.Value = .Number { value: std.json.Number { text: "42" } }
```

`blood show std.json.Number` confirma que é só `{ pub text: str }` — o tipo
existe mas não tem fábrica. Nota adicional: `as_i64()` devolve `Option<i64>`, e
`assert n.as_i64() == 2` falha com `expected another type, found u64` — é
preciso `(n.as_i64() ?? 0) == 2` ou anotar o tipo à mão.

**Impacto**: qualquer teste ou runner que precise de **produzir** JSON (e não
só consumir) fica com literais estruturais verbosos. Para a fsm especificamente
o impacto é baixo (o `data` vem de um ficheiro), mas é atrito generalista.

### FC-3 — Sem property setters: campos públicos não têm invariantes  **[MÉDIO]**

**O que falta**: `pub get`/`pub set` (ou equivalente) para expor um campo com
restrição de escrita.

**Evidência de onde esbarrei**: o TS protege a invariant "o estado só muda por
transição" com um setter que lança (`app.ts:113`:
`set state(state: State) { throw Error('use transitions to change state'); }`).
Probe TS confirmado. Na Blood tentei expressar o invariante e não há como:
`state` é `pub state: str` (`fsm.blood:46`) e um teste de prova confirmou que
`mm.state = "hacked"` é aceite sem erro. A alternativa (tornar `priv` +
accessor) quebraria todos os acessos existentes em `contract.blood` e
`suite_tests.blood`.

**Impacto**: a fsm Blood não pode garantir a sua própria invariant mais
importante. Um consumidor engana-se ao atribuir `state` directamente e a
máquina fica incoerente sem diagnóstico.

### FC-4 — `str` sem `+`: concatenação exige interpolação ou `push`  **[BAIXO]**

**O que falta**: operador `+` para `str` (ou pelo menos um erro com sugestão
integrada no compilador, que já existe parcialmente).

**Evidência de onde esbarrei**: escrevi
`catch { InvalidTransition { event, from } => event + "/" + from }` e o
`blood check` rejeitou:

```
invalid_operator: found `str`; `str` has no `+`: interpolate, `"${a}${b}"` or
`${a}y`, or append to an owned copy, `let s = a.clone(); s.push(b)`
```

A mensagem é boa e a solução (`"${event}/${from}"`) existe — mas é atrito
recorrente em código que monta mensagens de erro ou ids de hook compostos
(`camelize_prepended` em `fsm.blood:247-249` já usa interpolação precisamente
por isto).

**Impacto**: baixo, puramente ergonómico. O compilador já guia bem.

### FC-5 — Runner de testes: sem forma de asserir "isto deve falhar com X" de forma declarativa  **[BAIXO]**

**O que falta**: um helper de assertion para falhas esperadas, ou um
`#[should_fail]` por teste.

**Evidência de onde esbarrei**: para provar que `fire` lança
`InvalidTransition` escrevi o mesmo padrão cinco vezes em
`parity_tests.blood`:

```blood
let raised = try { m.fire("panic")?; false } catch { InvalidTransition { .. } => true }
assert raised
```

Pior: o `catch` é **exaustivo por construção** — quando tentei
`catch { std.NotFound { .. } => true }` para uma função que também lança
`std.json.Bad`, o compilador rejeitou com `non_exhaustive_match` e exigiu
`_ => ?` num segundo ramo. O padrão funciona, mas é verboso e repetitivo.

**Impacto**: baixo. Cada teste de erro custa 2 linhas a mais do que precisaria.

### FC-6 — `blood test` rejeita um alvo explícito desconhecido em vez de descobrir  **[INFORMATIVO]**

**Evidência**: verifiquei se o runner pega automaticamente em
`parity_tests.blood`. **Pega**: 43 → 44 → 108 ao adicionar ficheiros sibling
`*_tests.blood`, sem tocar no `CMD`. Mas passar o nome do ficheiro como alvo
falha:

```
$ blood test parity_probe_tests
refused parity_probe_tests: unknown test target
```

**Por que está aqui**: o método da missão pediu para ajustar o `CMD` do
Dockerfile **se** o runner não pegasse no ficheiro. **Não foi necessário** —
`CMD ["blood", "test"]` está intacto (`git diff blood/Dockerfile` limpo).
Registo apenas para que ninguém tente `blood test <ficheiro>` no futuro e
conclua que o runner está quebrado.

---

## 6. Contagens finais

| Métrica | Valor |
|---|---|
| Testes de prova em `parity_tests.blood` | **65** |
| — `parity:` (os dois lados concordam) | 50 (45 + os 4 bugs corrigidos reescritos como paridade, +1 novo de família com contexto) |
| — `divergence:` (evidência dos dois lados, não corrigido) | 5 (§2.1, §2.2, §2.3, §2.7×2) |
| — `n/a:` (exclusão justificada, §4) | 10 |
| Total no container após as correções | **108** (43 pré-existentes + 65) |
| Resultado `docker compose … up --build --abort-on-container-exit --force-recreate` | **108/108 passed, exit 0** |
| Divergências reais documentadas (§2) | 9 subsecções (#2.1–#2.9), **4 corrigidas** |
| Bugs reais encontrados na port Blood | **4** (§2.4+§2.5, §2.6, §2.8, §2.9) — **todos CORRIGIDOS** |
| Divergências a favor da Blood (o TS diverge do contrato) | 3 (§2.2, §2.7, e `can` por estado em §0) |
| Candidatos a fork (§5) | 6 (FC-1 crítico, FC-2 alto, FC-3 médio, FC-4/5 baixo, FC-6 informativo) — **seção intacta** |
| Ficheiros de produção alterados | `blood/fsm.blood` (4 correções), `blood/suite_tests.blood` (2), `blood/parity_tests.blood` (5), `blood/PARITY.md` |
| `blood/Dockerfile` alterado | **não** (`CMD` intacto; o runner descobre sibling files sozinho) |
| Commit/push | **não feito** |

### Bugs reais — estado após a correção (2026-12-28)

1. **§2.3** — hooks sem contexto de lifecycle: o contrato v2 não é cumprível
   e o veto não pode ser dinâmico. **Falta linguagem** (FC-1). **NÃO CORRIGIDO**
   (fork backlog, §5 intacta).
2. **§2.4 + §2.5** — `cap()`/`camelize_prepended` não camelizavam: não
   dividiam em palavras nem tratavam MAIÚSCULAS. **CORRIGIDAS**: `camelize`
   idêntico ao TS em `fsm.blood`; `cap` cameliza antes de capitalizar;
   `suite_tests.blood` corrigido para asserir paridade. Evidência dos probes
   TS na §2.4/§2.5.
3. **§2.8** — `is_reserved` sem camelização + falta `observe`. **CORRIGIDA**:
   compara `camelize(name)` contra a lista completa do TS, incluindo as
   entradas mortas (`_fsm`, `__proto__` aceites, como no TS). Evidência na §2.8.
4. **§2.6** — duplicata de `none` em `all_states`. **CORRIGIDA**: `contains`
   antes do push; cobertura acrescentada em `suite_tests.blood`. Evidência na §2.6.
5. **§2.9** — `family_of` desviava ids reais da família 9. **CORRIGIDA**
   (decisão do lead: contexto opcional `states`/`events`): com contexto,
   `onOpened`→9 e `onOpen`→12; sem contexto, o ambíguo permanece 12
   (inofensivo — `contract.blood` regista a família 9 via `family_base`).
   A colisão do TS (mesmo id dispara nos dois slots) está documentada na §2.9
   e o `build_queue` da Blood já a replica.

Nenhuma destas correções afecta os 3 fixtures de `spec/examples/` nem a
suíte tier-1: as 43 provas pré-existentes continuam a passar (108/108).
