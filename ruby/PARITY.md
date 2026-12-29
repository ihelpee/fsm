# PARITY.md — Auditoria de paridade Ruby vs core TypeScript de referência

**Escopo:** `ruby/lib/ihelpee_fsm.rb` (+ `ruby/test/test_contract.rb`,
`ruby/test/test_suite.rb`, `ruby/test/test_parity.rb`) contra a referência
TypeScript `ts/src/` (`jsm.ts`, `config/config.ts`, `app/app.ts`,
`util/camelize.ts`) e `ts/test/` (wildcards, transitions, lifecycle,
introspection, errors, issues), sob a régua do contrato v2
(`contracts/README.md`, `contracts/SUITE.md`, `spec/machine.schema.json`).

**Método:** cada comportamento observável do core TS foi **probedo com
node** contra o core construído (`cd ts && node -e` com `dist/cjs`,
node v24), e o mesmo comportamento foi assertado na engine Ruby. O
arquivo `ruby/test/test_parity.rb` (50 testes, 224 asserções) codifica
as provas; os comentários de cada teste citam a evidência TS.

**Resultado das suítes (Docker, `ruby/docker-compose.yml`, imagem
`ihelpee/fsm-rb-test`):** `108 runs, 651 assertions, 0 failures, 0 errors`
(28 do contract runner + 30 do suite portado + 50 de prova de paridade).

**Veredito geral: PARIDADE COM DIVERGÊNCIAS DOCUMENTADAS — D1 E D2
CORRIGIDAS (28/12/2026).** O contrato v2 (state, is, can/cannot, fire,
transitions, allStates/allTransitions, data, fila de lifecycle de 12
posições, halt, init, wildcards, no-op) está **corretamente coberto** pela
implementação Ruby. Das 12 divergências reais listadas abaixo (D1–D12),
**D1 (camelização de hook ids) e D2 (isolamento de data) foram corrigidas
em `ruby/lib/ihelpee_fsm.rb`** — ambas feriam requisitos explicitamente
portáteis do `contracts/SUITE.md` tier 1. As demais permanecem
documentadas (decisões intencionais, validação mais estrita que o core, ou
superfície TS-only fora do contrato).

## Legenda

- **PARIDADE** — Ruby casa com o core TS; evidência nos dois lados.
- **DIVERGÊNCIA** — divergência real; evidência dos dois lados no teste
  e nesta tabela; não corrigida.
- **NÃO APLICÁVEL** — não se aplica ao contrato v2 / à engine spec-driven,
  com justificativa.

## Tabela comportamento → TS → Ruby → veredito

| # | Comportamento | Core TS (evidência do probe) | Ruby `ihelpee_fsm.rb` | Veredito |
|---|---------------|------------------------------|-----------------------|----------|
| 1 | Estado inicial = `spec.init` | `new StateMachine({init:"green",…}).state === "green"` | `@state = init` | **PARIDADE** |
| 2 | `init` ausente | default pseudo-estado `'none'` (`config.ts` `configureInitTransition`) | `ArgumentError 'fsm: init state is required'` | **DIVERGÊNCIA D9** (documentada: schema exige `init`; decisão de paridade compartilhada com o port Python, comentada no lib) |
| 3 | Pseudo-estado `'none'` implícito em `allStates` | `allStates()` inclui `'none'` quando o init é string | só estados declarados no spec | **DIVERGÊNCIA D6** (documentada no header do lib; test_suite.rb assume) |
| 4 | `init` implícito listado como evento declarado | `allTransitions()` = `["init","warn"]`; `transitions()` de `'none'` inclui `"init"` | `init` implícito não aparece em `all_transitions`/`transitions` | **DIVERGÊNCIA D6** (documentada; test_suite.rb#test_all_transitions) |
| 5 | Custom init `{name, from, to}` disparado na construção | probe: estado `"complete"`, allStates `["booting","complete"]`, allTransitions `["boot"]`, transitions `[]` | idem (`test_parity.rb` re-prova) | **PARIDADE** |
| 6 | Custom init `{name, to}` (from default) | probe: estado `"A"`, allStates inclui `'none'` | `init_from = init['from'] || 'none'` | **PARIDADE** |
| 7 | Vetar o init na construção (hook retorna false) | probe: `onBeforeBoot→false` mantém estado `"booting"` | `observe()` só anexa pós-construção; callbacks registram no-op — veto na construção não expressível | **DIVERGÊNCIA D11** (mecanismo de hook diferente; contract v2 exige log reset pós-construção, então o contrato não cobre) |
| 8 | Instâncias independentes (issue #19) | probe: instâncias não compartilham state | test_suite.rb + test_parity.rb provam independência de state | **PARIDADE** (intent) — mas data diverge, ver D2 |
| 9 | `data` legível | probe: `fsm.value === 42` (mixin na instância) | `machine.data['value']` | **PARIDADE** (acessório idiomático, exigido pelo contract v2) |
| 10 | `data` default vazio | sem `data`, sem propriedades | `@data = spec['data'] || {}` | **PARIDADE** |
| 11 | **Isolamento de data entre instâncias** | probe: dois machines do mesmo options object são independentes (`f1.value=99` não afeta `f2.value===1`; mixin copia chave a chave) | `initialize` duplica o hash (`data.dup`): instâncias independentes como no TS | **CORRIGIDA (D2, 28/12/2026)** — era DIVERGÊNCIA D2 (spec['data'] por referência). Cópia rasa, igual ao mixin TS; test_parity.rb TestParityData#test_data_isolation_between_instances agora asserta a paridade |
| 12 | `data` como função | probe: avaliada no init (`dataFn: 1`) | um `Proc` vira o valor do data | **DIVERGÊNCIA D12** (superfície TS-only; schema só permite objeto — fora do contrato) |
| 13 | `from: '*'` transiciona de qualquer estado | ts/test/wildcards.test.ts; probe: stop funciona de todos os estados | `@wildcard[name] = to` | **PARIDADE** |
| 14 | `from` ausente = curinga | `config.ts`: `[transition.from || wildcard]` | `transition.fetch('from', WILDCARD)` | **PARIDADE** |
| 15 | `to: '*'` = no-op mantendo estado | `jsm.ts seek`: `to === wildcard → this.state` | `resolve_destination`: wildcard → `@state` | **PARIDADE** |
| 16 | issue #64 `{name, from:'*'}` sem `to` | probe: estado `'none'`, fire retorna `true`, repete sem efeito | `to.nil? → WILDCARD` | **PARIDADE** |
| 17 | No-op com múltiplos `from` | ts/test/wildcards.test.ts:215 | test_suite.rb#test_noop_with_multiple_from_states | **PARIDADE** |
| 18 | Precedência: mapping do estado vence curinga | `config.ts transitionFor`: `map[state][t] \|\| map[wildcard][t]`; probe: go de A cai em `S`, não `W` | `@map[@state][event] \|\| @wildcard[event]` | **PARIDADE** |
| 19 | `from` misto `["A","*"]` | probe: funciona dos dois jeitos | loop `froms.each` | **PARIDADE** |
| 20 | Estado destino nunca declarado como `from` entra em allStates | `mapTransition` adiciona `to`; probe: `["none","mystery"]` | `add_state(to) if to != WILDCARD` | **PARIDADE** |
| 21 | `to: null` | probe: falsy → curinga; can true, fire true, estado inalterado | `to.nil? → WILDCARD` | **PARIDADE** |
| 22 | `to: ''` | probe: falsy → curinga no-op (fire true, estado `"A"`) | `ArgumentError 'to state is required'` | **DIVERGÊNCIA D3** (intencional: comentário de paridade no lib + test_contract.rb exige o erro; schema proíbe `''` com minLength 1) |
| 23 | `from: []` | probe: nada registrado silenciosamente (can false, sem método gerado) | `ArgumentError 'from list is empty'` | **DIVERGÊNCIA D4** (validação mais estrita que TS; schema proíbe com minItems 1) |
| 24 | Transições de mesmo nome em estados diferentes | `mapTransition` sobrescreve `map[from][name]` | idem (`@map[from][name] = to`) | **PARIDADE** |
| 25 | **Ordenação de `transitions()`/`all_transitions`** | probe: ordem de **inserção** com **duplicatas**: `["zeta","alpha"]`; `["go","go"]` quando o mesmo evento mapeia do estado e do curinga | Ruby **ordena e deduplica** (`sort`, `Array#\|`) | **DIVERGÊNCIA D5** a favor do Ruby: o contract v2 exige ordenado ("sorted"); o core TS não ordena. Ruby segue o contrato |
| 26 | Nomes de evento com dash/underscore no fire | método dinâmico camelizado (`doWithDash()`) | fire recebe o nome bruto `"do-with-dash"` | **PARIDADE** (decisão documentada: API spec-driven sem métodos dinâmicos; o disparo em si funciona) |
| 27 | **Camelização de hook ids** | probe: `do-with-dash` → `onBeforeDoWithDash`; `has-dash` → `onLeaveHasDash`; `GO`/`SECOND_STATE` → `onBeforeGo`/`onEnterSecondState` (util/camelize.ts) | `camelize()` implementada verbatim de ts/src/util/camelize.ts + `camelize_prepend()` = `camelize.prepended` | **CORRIGIDA (D1, 28/12/2026)** — era DIVERGÊNCIA D1 (`cap()` só capitalizava a primeira letra). SUITE.md tier 1 exigia camelization; test_parity.rb TestParityCamelize (3 testes) prova as ids camelizadas, os ids brutos que NÃO disparam, e as regras de borda |
| 28 | **Fila de lifecycle de 12 posições** | `jsm.ts transit`: onBeforeTransition, onBefore[T], onLeaveState, onLeave[from], onTransition, doTransit, onEnterState, onEnter[to], on[to], onAfterTransition, onAfter[T], on[T] | `run_lifecycle` steps idênticos (12 entradas, posição 6 = mudança de estado) | **PARIDADE** (probe TS vs probe Ruby: mesma sequência de 11 ids) |
| 29 | Halt antes da mudança de estado | probe: veto em posições 1–5 → fire `false`, estado `"none"` | idem; fire retorna `false` | **PARIDADE** |
| 30 | Halt depois da mudança de estado | probe: veto em posições 7–12 → fire `false`, estado `"complete"` (mudança já ocorreu) | idem | **PARIDADE** |
| 31 | Halt só em `false` estrito | `jsm.ts`: `result === false`; nil/true/valor truthy continuam | `hook.call(ctx) == false` — probe: nil/true/"false"/0 não vetam | **PARIDADE** |
| 32 | Vetor de veto em cada posição | probe TS: veto em on{State} e on{Event} (posições 9 e 12) | test_parity.rb prova as 11 posições vetáveis | **PARIDADE** |
| 33 | No-op pula enter/leave | probe: none→none dispara só 6 ids (before/transition/after) | `only_when_changed` no steps | **PARIDADE** |
| 34 | Hooks de transições multi-from/to usam from/to certos | ts/test/lifecycle.test.ts:739 | idem (onLeave[from], onEnter[to]) | **PARIDADE** |
| 35 | Exceção em hook não é engolida (issue #17) | `failTransit` propaga; probe: throw pós-mudança deixa estado mudado | propaga (RuntimeError); test_suite + test_parity provam pós-mudança | **PARIDADE** |
| 36 | **Contexto do lifecycle** | core: `{transition, from, to, fsm, event}` com `event` **reatribuído ao id do hook** à medida que a fila avança, e referência viva `fsm` | Ruby: `{event, from, to, transition}` com `event` = evento disparado (estável), sem `fsm` | **DIVERGÊNCIA D7** a favor do Ruby: contract v2 README especifica "{ event, from, to, transition } (event/transition = evento disparado)" — o core TS diverge do próprio contrato; Ruby segue o contrato |
| 37 | `is(string)` e `is(lista)` | `jsm.ts is()`; probe: lista true/false corretos | `target.is_a?(Array) ? include? : ==` | **PARIDADE** |
| 38 | `can?`/`cannot?` são negações; evento desconhecido nunca disponível | probe: `can("nope") === false` | `@map.fetch(@state,{}).key? \|\| @wildcard.key?` | **PARIDADE** |
| 39 | Evento declarado só de OUTRO estado: can false no contrato | probe TS: can("x") false após sair de A | idem (lookup só no estado atual + curinga) | **PARIDADE** (linguagem do contract v2: rejeição no fire) |
| 40 | `transitions()` = específicos + curinga | probe: curinga sempre incluído | `keys \| @wildcard.keys` | **PARIDADE** (ordenção: ver D5) |
| 41 | Transição inválida: **erro** + estado inalterado | probe: `Exception "transition is invalid in current state"` com `{transition, from, to, current}` | `InvalidTransition` (StandardError) com `{event, from_state}`; estado inalterado | **PARIDADE** no comportamento de contrato; **DIVERGÊNCIA D8** na superfície do erro (classe/campos idiomáticos Ruby vs Exception JS — TS `to` é `undefined`; Ruby não expõe `to`, que é sempre inválido nesse caso) |
| 42 | Fire de evento inexistente lança | probe: mesma Exception de inválida | `InvalidTransition` | **PARIDADE** |
| 43 | Spec inválido: init `''` / vazio | n/a (JS aceita qualquer string; o schema proíbe) | `ArgumentError` | **PARIDADE** (dentro do schema; Ruby é mais estrito que o core, coerente com o contract runner) |
| 44 | Família de callbacks desconhecida | n/a (TS não tem callbacks JSON — hooks são métodos) | `ArgumentError` | **NÃO APLICÁVEL** ao TS; extensão Ruby documentada (rejeita em vez de ignorar) |
| 45 | Estado não pode ser setado diretamente | probe: setter lança `"use transitions to change state"` | `attr_reader` → `NoMethodError` na atribuição | **PARIDADE** (mesma garantia, mecanismo idiomático) |
| 46 | Reserved transition names (security tier 1) | probe: `name:"state"` lança `transition name "state" is reserved` (RESERVED_NAMES em config.ts) | não há método dinâmico gerado (fire recebe string), então não há colisão de namespace; a validação não se aplica | **NÃO APLICÁVEL** com justificativa: a superfície que o guard protege (nome de transição virando membro de objeto) não existe no design Ruby spec-driven. Risco residual nulo comprovado: nenhum estado/hook id colide com API (estado vai para hash, hooks para array próprio) |
| 47 | `can()` durante transição em andamento (pending) | probe: `can("other") === false` durante lifecycle (jsm.ts `isPending`) | engine síncrona single-thread; não há janela pending observável externamente | **NÃO APLICÁVEL** (comportamento sem equivalente observável no modelo síncrono; async é tier 3) |
| 48 | Observadores dinâmicos `observe({event: fn})` com cache/invalidação | `jsm.ts observe` + observerCache | Ruby tem `observe(hook_id, hook)` para logs (contract runners) | **PARIDADE parcial** (anexação dinâmica existe); a semântica TS-only de observer genérico é tier 3 (SUITE.md) |

## Divergências (resumo com evidência)

| ID | Comportamento | TS (probe) | Ruby (probe) | Impacto |
|----|---------------|------------|--------------|---------|
| D1 | Camelização de hook ids | `onBeforeDoWithDash`, `onEnterSecondState` | **CORRIGIDA (28/12/2026)**: `camelize()` + `camelize_prepend()` idênticas ao TS; ids agora camelizadas | ~~Médio~~ **Resolvido.** Evidência do probe TS (node v24, `cd ts && node -e` com `dist/cjs`): método `doWithDash()` dispara exatamente `["onBeforeDoWithDash","onLeaveHasDash","onEnterHasUnderscore","onAfterDoWithDash"]` e `go()` dispara `["onBeforeGo","onLeaveFirst","onEnterSecondState","onAfterGo","onGo"]` (ids brutos `"onBeforeDo-with-dash"`/`"onBeforeGO"` nunca disparam). Ruby: suíte verde com os ids camelizados e os brutos assertados como ausentes (test_parity.rb TestParityCamelize) |
| D2 | Isolamento de data entre instâncias do mesmo spec | independente (mixin copia chaves) | **CORRIGIDA (28/12/2026)**: `initialize` faz `data.dup` (cópia rasa, igual ao mixin TS — valores aninhados continuam compartilhados por referência nos dois lados) | ~~Médio~~ **Resolvido.** Evidência do probe TS (node v24): com `opts={data:{value:1}}` compartilhado, `f1.value=99` deixa `f2.value===1` e `opts.data.value===1`. Ruby: `m1.data['value']=99` deixa `m2.data['value']===1` e o spec hash intocado; `refute_same m1.data, m2.data` (test_parity.rb TestParityData#test_data_isolation_between_instances) |
| D3 | `to: ''` | curinga no-op (falsy) | ArgumentError | Baixo — decisão intencional documentada no lib; schema proíbe |
| D4 | `from: []` | silencioso (nada registrado) | ArgumentError | Baixo — mais estrito; schema proíbe |
| D5 | Ordenação/dedup de transitions/all_transitions | inserção, com duplicatas | ordenado, deduplicado | Nenhum contra o contrato — Ruby segue o contract v2 ("sorted"); o core TS é que não ordena |
| D6 | Pseudo-estado `'none'` implícito e `init` como evento declarado | presentes em allStates/allTransitions | ausentes | Baixo — decisão documentada (schema exige init; compartilhada com port Python) |
| D7 | Contexto do lifecycle (`event` mutável, ref `fsm`) | `{transition,from,to,fsm,event(id do hook)}` | `{event,from,to,transition}` (evento estável) | Nenhum contra o contrato — Ruby segue o README do contract v2; o core TS diverge do próprio contrato |
| D8 | Superfície do erro de transição inválida | `Exception` JS com `{transition,from,to,current}` | `InvalidTransition` com `{event,from_state}` | Baixo — idiomático; comportamento de contrato (raise + estado intacto) igual |
| D9 | `init` ausente | default `'none'` | ArgumentError | Baixo — decisão documentada; schema exige init |
| D11 | Vetar o init custom na construção | possível via methods; estado fica em `from` | não expressível (observe pós-construção; callbacks são no-op) | Baixo — fora do contrato (contract v2 exige reset do log pós-construção). **Nota de simetria (PARITY-GAPS.md P3):** o padrão "spec.callbacks registra no-op" é o mesmo do Rust (rust/PARITY.md — os callbacks do spec não têm efeito observável; o comportamento real vem via observe()). Decisão registrada: manter — o veto no init é superfície TS-only e o contrato v2 já exige reset do log pós-construção |
| D12 | `data` como função | avaliada no init | Proc armazenado como valor | Baixo — superfície TS-only; schema só permite objeto |

## Exclusões justificadas (TS-only, SUITE.md tier 3 — não portadas de propósito)

- **Async/promise lifecycle, `isPending`, onPendingTransition** — o contrato
  v2 é explicitamente síncrono ("the contract is synchronous-only").
- **Destinos condicionais (`to` como função) e `can()` com args** — API TS;
  o schema só permite `to: string`.
- **Plugins (history, visualize, guards-plugin)** — add-ons TS; o veto do
  guards-plugin é exatamente o mecanismo de halt do lifecycle, já coberto.
- **`observeUnchangedState`** — opção TS (probe: dispara enter/leave em
  no-op); fora do schema.
- **`defineMachine`/tipos, factory/apply, métodos dinâmicos gerados** —
  superfície de API TS; a intenção (independência de instâncias, issue #19)
  é coberta.
- **Guards de prototype pollution / nomes reservados JS** — específicos de
  JS; ver linha 46 da tabela: sem método dinâmico não há namespace de objeto
  a proteger.

## Como reproduzir

```bash
# suítes Ruby (engine + contrato + prova de paridade)
cd /Volumes/dev/ihelpee/fsm-core && \
  docker compose -f ruby/docker-compose.yml up --build --abort-on-container-exit --force-recreate
# esperado: 108 runs, 651 assertions, 0 failures, 0 errors

# probes da referência TS (exemplo, de ts/)
node -e 'const S=require("./dist/cjs/index.js").default;
  const f=new S({init:"A",transitions:[{name:"x",from:"A",to:"B"}],
    methods:{onBeforeDoWithDash:()=>console.log("camel id fired")}});'
```

*Gerado pela auditoria de paridade (parity-ruby). Correção D1/D2
(28/12/2026): `ruby/lib/ihelpee_fsm.rb` (camelize/camelize_prepend + dup
de data) e `ruby/test/test_parity.rb` (TestParityCamelize e
TestParityData#test_data_isolation_between_instances agora assertam a
paridade) alterados; este relatório atualizado.*
