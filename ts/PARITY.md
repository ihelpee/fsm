# PARITY — auditoria do core TypeScript contra o contrato v2

Data da auditoria: 2026-12-28 · commit base: `6c16d08` · pacote: `@ihelpee/fsm` 0.1.0
Referência do contrato: `contracts/README.md` (v2) e `spec/machine.schema.json`.
Fontes auditadas: `ts/src/jsm.ts`, `ts/src/config/config.ts`, `ts/src/app/app.ts`,
`ts/src/util/camelize.ts`, `ts/src/util/mixin.ts`, `ts/src/define.ts`, `ts/src/plugin.ts`,
`ts/src/plugins/guards.ts`.

Método: leitura do código-fonte + suíte completa (`npx jest`) + probes de
comportamento-limite contra `dist/cjs` construído do código atual (`npm run build`).
Todos os probes citados abaixo foram executados e reproduzem os resultados aqui.

## 0. Veredito geral

**O core é fiel ao contrato v2 em toda a semântica observável pelas fixtures**
(inicialização, can/cannot, fire, lifecycle de 11 hooks na ordem documentada,
halt, wildcard, no-op, data, reserved names, segurança `__proto__`). A suíte
completa passa: **25 suites / 163 testes / 0 falhas**, incluindo
`test/contract.test.ts` (runner v2 sobre os 3 fixtures de `spec/examples/`).

Existem **3 divergências código-vs-documento** (§3) — todas na direção
"documento mais estrito que o código" ou "documento vago"; nenhuma afeta os
fixtures v2. Elas devem ser resolvidas por decisão do dono do contrato
(contract README) ou correção posterior — **nada foi corrigido nesta auditoria**.

## 1. Tabela contrato v2 documentado → comportamento real

| # | Contrato documentado (README v2) | Comportamento real do core | Veredito |
|---|---|---|---|
| 1 | `state` começa em `spec.init` | `JSM` nasce em `config.init.from` (= `"none"`); a construção dispara a transição implícita `init` (`none → init`), então `state === spec.init` ao final do construtor. Sem `init`: `state === "none"`. | ✅ FIEL |
| 2 | `is(target)`: igualdade com string | `is(str)` compara exato; extensão TS: aceita array (contém). | ✅ FIEL (+extensão) |
| 3 | `can(event)`: mapeamento do estado vence; senão wildcard `*`; eventos desconhecidos nunca disponíveis | `transitionFor(state, ev)` = `map[state][ev] || map["*"][ev]`; sem entrada → `false`. **Nota do README diverge**: o README diz que evento declarado para OUTRO estado é "available" em `can()`; o código (e o fixture traffic-light) retornam `false`. Ver achado D1. | ⚠️ FIEL AO FIXTURE / README diverge (D1) |
| 4 | `can()` também retorna `false` durante transição pendente | `can()` inicia com `if (this.isPending()) return false;` — vale inclusive para hooks async pendentes. | ✅ FIEL |
| 5 | `cannot(event)` = negação de `can` | `return !this.can(...)`. | ✅ FIEL |
| 6 | `fire(event)`: resolve destino (estado vence, depois wildcard); sem mapeamento → **erro** e estado inalterado | `seek()` resolve; sem entrada → `transit` chama `onInvalidTransition` → `throw Exception("transition is invalid in current state")` antes de qualquer hook; estado intocado. | ✅ FIEL |
| 7 | `fire` com mapeamento: roda lifecycle, move e retorna `true`, ou `false` quando hook halted | `observeEvents` retorna `endTransit(true)` quando a fila termina sem veto; `false` no veto. **Nuance**: o valor retornado é o resultado do ÚLTIMO observer executado (`previousResult`), então um último hook que retorne `42`/`null` faz `fire` retornar `42`/`null`, não `true`/`false`. Ver fato GT-14. | ✅ FIEL (com nuance GT-14) |
| 8 | `transitions()`: eventos disponíveis do estado atual (estado + wildcard), **ordenados** | `Object.keys(map[state]).concat(Object.keys(map["*"]))` — **sem ordenação** (ordem de inserção) e **sem deduplicação** (evento no mapa do estado E no wildcard aparece duas vezes). Ver achado D2. | ⚠️ DIVERGE (D2) |
| 9 | `allStates()` / `allTransitions()`: todo estado/evento declarado, **ordenados** | Arrays de inserção (`states`, `transitions`), sem sort; `init` aparece em `allTransitions()`. Ver achado D2. | ⚠️ DIVERGE (D2) |
| 10 | `data`: key/value de `spec.data` legíveis da máquina | `mixin(this.context, config.data.apply(context, args))` no construtor; objeto → clonado por mixin (chaves próprias, `__proto__` ignorado); função → recebe os args do construtor; ausente → `{}`. | ✅ FIEL |
| 11 | Fila fixa de 12 posições (tabela do README) | `transit()` monta a fila com exatamente 12 itens: onBeforeTransition, onBefore[Ev], onLeaveState*, onLeave[From]*, onTransition, **doTransit** (posição 6), onEnterState*, onEnter[To]*, on[To]*, onAfterTransition, onAfter[Ev], on[Ev]. `*` = só quando `from !== to` (a menos de `observeUnchangedState`). Ordem bate 1:1 com a tabela. | ✅ FIEL |
| 12 | Hook dispara só quando o evento está listado no alvo (families 3/5/7 são wildcards por natureza) | TS não consome `callbacks` JSON — o runner de contrato (`test/contract.test.ts`) traduz `callbacks` em métodos de instância. No core, um hook `onLeaveState` roda em toda transição com mudança de estado; o "firing condition" do contrato vive no runner. Fatos de paridade em GT-1…GT-4. | ✅ FIEL (via runner) |
| 13 | Hook ids camelizam o alvo: `open` → `onBeforeOpen`; `closed` → `onLeaveClosed` | `camelize.prepended`: alvo camelize primeiro (`_`/`-` removidos, 1ª palavra minúscula,resto lower), depois prefixo + inicial maiúscula. `open-door` → `onBeforeOpenDoor`. Método gerado por transição = `camelize(name)`; nome bruto `open-door` NÃO vira método. | ✅ FIEL |
| 14 | Init implícito: construção dispara transição `init` de pseudo-estado para `spec.init`; hooks cujas listas não incluem `init` não disparam na construção | Transição `init` ativa (`active: true`) é disparada no fim do construtor; hooks genéricos (onBeforeTransition etc.) DISPARAM durante a construção (o runner reseta o log depois — o contrato documenta isso). Veto no init não lança: construtor só ignora o resultado. | ✅ FIEL |
| 15 | Halt: hook retorna `false` (booleano) → transição para; hooks subsequentes não rodam; `fire` retorna `false`; halt antes do passo 6 → estado inalterado; depois → estado já mudou | Probe em cada posição 1–11 (GT-6): posições 1–5 → estado inalterado; 6–11 → estado já mudou; `fire` sempre `false`; hooks após o veto nunca rodam. Qualquer outro retorno (incluindo `true`, `null`, `0`, `""`, `undefined`) continua. | ✅ FIEL |
| 16 | Contexto do hook `{ event, from, to, transition }` | Objeto real: `{ transition, from, to, fsm, event }` — contém `fsm` (a máquina) a mais, e `event` = **id do hook em execução** (ex.: `onBeforeOpen`), não o nome do evento disparado. Ver GT-5. | ✅ FIEL (+`fsm`; semântica de `event` ≠ nome do evento) |
| 17 | Wildcard `*`: transição `from: "*"` disponível de qualquer estado; `to: "*"`/`to` ausente = no-op | `from` ausente ou `"*"` → entrada no `map["*"]`; `to` ausente ou `"*"` → `seek` retorna o estado atual → no-op (passos 3/4/6/7/8/9 pulados, `fire` = `true`). Estado com nome literal `"*"` colide com o mapa wildcard (init `"*"` fica preso em `"none"`). GT-7, GT-8. | ✅ FIEL |
| 18 | Segurança `__proto__` | `map` e mapas de lifecycle com prototype nulo; `mixin` ignora chave `__proto__`; transição chamada `__proto__` vira método `Proto` (camelize) e **não** polui o prototype; data com `__proto__` não polui. | ✅ FIEL |
| 19 | Reserved names | `addTransition` rejeita `camelize(name)` ∈ `RESERVED_NAMES` com `Error("transition name … is reserved")`. Lista cobre `state,is,can,cannot,observe,transitions,allTransitions,allStates,onInvalidTransition,onPendingTransition,__proto__,constructor,prototype,hasOwnProperty,toString,valueOf,_fsm`. **Não cobre** `isPending`, `init`, `context`, `config`, `observers`, `pending`, `observerCache`. Ver achado D3. | ✅ FIEL (lista parcial por design) |
| 20 | `observeUnchangedState` (fora do escopo v2, superfície TS) | Quando presente nas options, `changed = observeUnchangedState || (from !== to)`: com `true`, self-loop roda os passos 3/4/7/8/9 também. | ✅ (extensão TS documentada no tipo) |

## 2. Fatos de ground truth para os auditores das outras linguagens

Cada fato foi confirmado por probe executado contra `ts/dist/cjs` (Node 24).
Use estes fatos como oracle; é aqui que as implementações mais erram.

**GT-1 — A transição implícita `init` percorre a fila completa.**
Na construção, a máquina dispara `init` de `"none"` para `spec.init`. Todos os
hooks genéricos disparam: ordem observada com `init: "ready"` e todos os hooks
registrados: `onBeforeTransition, onBeforeInit, onLeaveState, onTransition,
onEnterState, onEnterReady, onReady, onAfterTransition, onInit`.
Consequências: (a) `onLeaveState` dispara no init (from=`none` ≠ to);
(b) o runner de contrato DEVE resetar o log de hooks após a construção
(o contrato diz isso explicitamente); (c) hook que retorna `false` no init não
lança nada — o construtor apenas ignora o resultado (probe Z1: `state: none`,
sem exceção).

**GT-2 — `none` é um estado real e aparece em `allStates()`.**
`new SM({transitions:[...]})` sem `init` → `state === "none"` e
`allStates()` começa com `"none"`. `transitions()` em `"none"` lista apenas
transições com `from: "*"` ou do mapa init.

**GT-3 — O método da transição é `camelize(nome)`, não o nome bruto.**
`open-door` → método `openDoor`; `close_door` → `closeDoor`; `ALREADY` →
`already` (1ª palavra minúscula). O nome bruto com hífen NÃO é método.
Hook ids seguem a mesma camelize: estado `dark_mode` → `onEnterDarkMode`,
`onDarkMode`; transição `toggle-x` → `onBeforeToggleX`, `onToggleX`.

**GT-4 — `fire` SEM mapeamento lança ANTES de qualquer hook e não roda lifecycle.**
Erro: `Exception("transition is invalid in current state")` com campos
`transition/from/to/current`. Estado inalterado, `pending` nunca fica true.
Isso inclui evento inexistente no spec.

**GT-5 — Contexto do hook: `event` é o ID do hook, não o nome do evento.**
Durante `onBeforeOpen` de `open`, `lifecycle.event === "onBeforeOpen"`;
`lifecycle.transition === "open"`. O objeto também traz `fsm` (a instância),
`from`, `to`. Linguagens que reportarem `event === "open"` aqui divergem do core.

**GT-6 — Halt em cada uma das posições da fila (probe exaustivo, veto em
`closed → opened` via `open`, máquina fresca por caso).**

| Posição | Hook | fire | state depois | hooks que rodaram |
|---|---|---|---|---|
| 1 | onBeforeTransition | false | closed | 1 |
| 2 | onBeforeOpen | false | closed | 1,2 |
| 3 | onLeaveState | false | closed | 1–3 |
| 4 | onLeaveClosed | false | closed | 1–4 |
| 5 | onTransition | false | closed | 1–5 |
| 6* | (doTransit — mudança de estado) | — | **opened** | — |
| 7 | onEnterState | false | **opened** | 1–7 |
| 8 | onEnterOpened | false | opened | 1–8 |
| 9 | onOpened | false | opened | 1–9 |
| 10 | onAfterTransition | false | opened | 1–10 |
| 11 | onAfterOpen | false | opened | 1–11 |
| 12* | (fim de fila) | true | opened | todos |

\* posição 6 é o passo interno `doTransit` (não é hook do usuário).
Regra: halt nas posições 1–5 → estado inalterado; 7–12 → estado já mudou
(passo 6 já ocorreu). `fire` retorna `false` em qualquer veto.
Só o booleano `false` veta: `undefined`, `null`, `0`, `""`, `true` continuam
(probe com cada valor).

**GT-7 — `to` ausente (ou `"*"`) é no-op completo.**
`{ name: "noop", from: "a" }` (sem `to`) → `seek` devolve o estado atual;
`fire` = `true`, estado igual; passos 3/4/6/7/8/9 são PULADOS
(`changed === false`); hooks 1,2,5,10,11,12 disparam normalmente
(probe: `onBeforeTransition, onBeforeNoop, onTransition, onAfterTransition,
onAfterNoop, onNoop` — e `onLeaveState`/`onEnterState` NÃO).

**GT-8 — `from` ausente (ou `"*"`) registra no mapa wildcard.**
A transição fica disponível de QUALQUER estado (`can` true em todo estado,
`transitions()` sempre a inclui). `from` como array registra uma entrada por
estado. Nome duplicado em dois estados: `allTransitions()` lista uma vez,
`map[estado]` guarda por estado; se o mesmo nome existir também no wildcard,
`transitions()` o devolve DUPLICADO (probe: `["go","go"]`) e o mapeamento do
estado vence na resolução.

**GT-9 — `can()` durante pendência retorna `false`, inclusive async.**
Dentro de um hook `onBeforeTransition` síncrono: `can(other) === false` e
`isPending() === true`. Com hook async pendente: idem. `fire` concorrente
lança `Exception("transition is invalid while previous transition is still in
progress")` (probe V1). `cannot` é a negação exata.

**GT-10 — `can()` NUNCA lança.**
`to` como função que lança ao ser sondada → `can` retorna `false`
(probe: fn que lança → `false`; fn que devolve `undefined` → `false`).
`to` ausente/`null` → `false`. Atenção: para `to` condicional, `can()`
AVALIA a função — as mesmas args do fire devem ser passadas.

**GT-11 — `transitions()` e `allStates()`/`allTransitions()` NÃO são ordenadas
no core (ordem de inserção), e `transitions()` pode duplicar** (GT-8).
O contrato documenta "sorted" — ver achado D2. Outras linguagens que
ordenarem estão DIVERGENTES do core mesmo "cumprindo o documento"; o time do
contrato precisa decidir (ordenar no core ou tirar "sorted" do README).
Enquanto isso, fixtures não devem depender da ordem.

**GT-12 — Reserved names: rejeição por `camelize(name)`.**
Lista completa do core (config.ts): `_fsm, state, is, can, cannot, observe,
transitions, allTransitions, allStates, onInvalidTransition,
onPendingTransition, __proto__, constructor, prototype, hasOwnProperty,
toString, valueOf`. Erro: `transition name "<nome>" is reserved`.
**Nuance crítica**: a checagem compara `camelize(name)`, então
`camelize("_fsm") === "Fsm"` — a entrada `'_fsm'` na lista é **inalcançável**
(uma transição chamada `_fsm` passa e vira o método `Fsm`; probe GT-12).
**Não** reservadas (aceitas como nome de transição): `isPending`, `init`,
`context`, `config`, `observers`. Transição chamada `__proto__` é aceita e
vira o método `Proto` (camelize) — sem poluição de prototype.

**GT-13 — Segurança `__proto__`.**
(a) `data` com chave `__proto__` (via `JSON.parse`): a chave é ignorada pelo
mixin; `{}` global não é poluído. (b) mapas internos (`map`, lifecycle) são
null-prototype. (c) estado chamado `"__proto__"` funciona
(`allStates()` inclui `"__proto__"`; transições de/para ele resolvem).
(d) `init: "*"` com wildcard padrão `"*"`: a entrada init cai no mapa
wildcard e o estado fica `"none"` — colisão documento/livre escolha; fixtures
não devem usar `"*"` como nome de estado.

**GT-14 — Valor de retorno de `fire` é o resultado do ÚLTIMO observer.**
Fim de fila devolve `previousResult === undefined ? true : previousResult`.
Ou seja: último hook retornando `42` → `fire` devolve `42` (probe Q1);
`null` → `null`; `undefined`/ausente → `true`. Veto → `false` sempre.
Linguagens que retornarem sempre `true` após lifecycle completo divergem do
core nesse caso-limite (invisível nas fixtures, visível em API pública).

**GT-15 — Observer que lança: erro propaga e `pending` é limpo.**
Throw síncrono em qualquer hook → exceção propaga ao chamador,
`isPending()` volta a `false` (correção do bug #171), estado pode já ter
mudado se o throw ocorreu após o passo 6 (probe R1: throw em `onGo` com
`from=a,to=b` → estado `b`, pendência limpa, refire possível).

**GT-16 — `data` como função recebe os args do construtor ESPALHADOS.**
`config.data.apply(context, args)` — o primeiro parâmetro da função de data é
o PRIMEIRO argumento do construtor (não um array): `new Ctor(true)` chama
`data(true)`. Objeto → mesclado como chaves próprias. Ausente → dados vazios.

**GT-17 — `observe()` dinâmico vale para a próxima transição, não a atual.**
A fila de observers de cada evento é capturada no momento do `transit()`
(snapshots por evento com cache invalidado em `observe()`); observer
anexado durante um hook só dispara no próximo fire (probe T1/T2).

**GT-18 — Self-loop com `observeUnchangedState` ausente (default).**
`{ name: "self", from: "a", to: "a" }`: `changed === false` → ordem real dos
hooks: `onBeforeSelf, onTransition, onAfterSelf, onSelf` (passos 3/4/6/7/8/9
pulados). Com `observeUnchangedState: true`, entram também onLeaveState,
onLeaveA, onEnterState, onEnterA, onA (na mesma posição relativa da fila).

**GT-19 — Setter de `state` sempre lança.**
`m.state = "x"` → `Error("use transitions to change state")`, inclusive em
máquinas criadas via `factory(Class, opts)` (o getter/setter da classe
derivada sobrepõe qualquer propriedade de classe base).

**GT-20 — `init` pode ser string ou objeto (superfície TS além do schema).**
String → `to = init`, de `none`. Objeto `{name, from, to}` → mesclado sobre
o default. Objeto sem `to` no init ativo → `fire` inválido LANÇA na
construção (probe B3). `init` e nome de transição podem colidir
(`init: "go"` + transição `"go"` é aceito; o mapa init fica em `map["none"]`).

## 3. Achados de divergência código-vs-documento

Nenhum foi corrigido (restrição da missão). Ordenados por relevância.

**D1 — README v2, seção "can(event)": a nota sobre disponibilidade por
outro estado contradiz o código E o próprio fixture.**
README: "an event declared for *another* state is still 'available' here —
availability is per-event-name, and the rejection happens at fire time".
Código (`jsm.can` → `config.transitionFor`): evento só é disponível se existe
no mapa do estado atual OU no wildcard; evento declarado apenas para outro
estado retorna `false`. O fixture `traffic-light.json` exige exatamente isso
(`invalid: panic from green` com `can=false`), e o runner passa — ou seja, o
**contrato executável (fixture) e o código concordam; a nota em prosa do
README está errada/desatualizada**. Risco de paridade: alto — as 9 outras
linguagens podem seguir a prosa e falhar no fixture. Recomendação: o dono do
contrato remover/corrigir a nota (o comportamento correto é o do fixture).

**D2 — README v2 diz "sorted" para `transitions()`, `allStates()`,
`allTransitions()`; o core não ordena.**
`config.transitionsFor` = concatenação de chaves (inserção), com possível
duplicação (GT-8/GT-11); `allStates()`/`allTransitions()` = arrays de
inserção. Nenhuma fixture verifica ordenação, então a suíte passa. Decisão
necessária: ordenar no core (mudança de comportamento público) ou remover
"sorted" do README. Enquanto não decidirem, auditores de outras linguagens
devem tratar a ordem como NÃO observável (GT-11).

**D3 — Reserved names: cobertura parcial + uma entrada morta.**
(a) `RESERVED_NAMES` não inclui `isPending`, `init`, `context`, `config`,
`observers`, `pending`, `observerCache`. Uma transição chamada `isPending`
cria o método `isPending` sobrepondo o método público de consulta (o core
aceita silenciosamente — probe GT-12). O documento não lista nomes
reservados (nem deveria, provavelmente), mas a lista do código é menor que a
superfície pública — vale uma decisão de endurecimento.
(b) **Entrada morta**: `'_fsm'` está na lista, mas a checagem compara
`camelize(name)` — e `camelize("_fsm")` é `"Fsm"` (o split em `_` remove o
prefixo). Uma transição chamada `_fsm` **não é rejeitada**; vira o método
`Fsm`. A intenção de proteger o membro interno `_fsm` não é alcançada por
esse caminho (embora `_fsm` como nome de método não colida com nada prático,
pois o interno é gravado após os métodos gerados — na verdade
`config.allTransitions().forEach` sobrescreve `this[camelize(transition)]`
ANTES de `new JSM`, e `this._fsm = new JSM(...)` é atribuído depois, então a
instância interna sobrevive; o risco real é apenas semântico).
Baixo risco (nomes exóticos), mas é uma divergência entre a "segurança
declarada" no código e a segurança efetivamente implementada.

**Observações menores (não são divergências, mas facts que causam surpresa):**
- `lifecycle.event` é o id do hook, não o evento (GT-5) — o README descreve
  `{ event, from, to, transition }` com "`event`/`transition` = the event
  being fired", o que é literalmente falso para `event` no core.
  **Este é um 4º candidato a achado de prosa-vs-código**: README linha
  78-79 diz que `event` = evento disparado; o core define `event` = nome do
  hook em execução (`onBeforeOpen`). Classificado junto com D1 como
  imprecisão de prosa; o runner de contrato não asserta `event`.
- `_fsm.fire("go")` sem argumento lança `TypeError` (`args.unshift` em
  `undefined`) — API interna só é segura com `args` como array; a API
  pública gerada (`m.go()`) sempre passa `[]`.
- Hook async genérico (`onBeforeTransition` devolvendo Promise) faz a
  **construção** da máquina assíncrona quando o init dispara esse hook —
  a máquina fica em `"none"` até a promise resolver, e um `fire` logo após
  o construtor pode lançar "invalid". Linguagens com hooks async devem
  ignorar/escalar o init ou replicar o comportamento (o contrato é
  síncrono-only, então fora do escopo v2).

## 4. Evidência da suíte

```
$ cd ts && npx jest          # suíte original (antes desta auditoria)
Test Suites: 25 passed, 25 total
Tests:       163 passed, 163 total

$ cd ts && npx jest          # após adicionar test/parity_probes.test.ts (20 probes)
Test Suites: 26 passed, 26 total
Tests:       183 passed, 183 total
```

Os probes de paridade foram consolidados em `ts/test/parity_probes.test.ts`
(novo; nada de `src/` ou testes existentes foi alterado).

`test/contract.test.ts` (runner v2) passa sobre os 3 fixtures
(`lifecycle.json`, `traffic-light.json`, `vertical-door.json`), incluindo os
2 casos `halted` do lifecycle (veto em `onBeforeOpen` e `onEnterOpened` —
 este último confirma GT-6 posições ≥6: estado JÁ mudou para `opened`
 conforme o fixture `"state": "opened"` exige).

Build: `npm run build` regenerado nesta auditoria antes dos probes;
`dist/cjs` corresponde ao código auditado.

*Relatório gerado pelo auditor de paridade `parity-ts-core`. Não foram
alterados `src/`, testes existentes, nem feito commit.*