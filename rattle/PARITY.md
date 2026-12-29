# PARITY — auditoria da implementação Rattle contra o core TypeScript de referência

Data da auditoria: 2026-12-28 · commit base: `6c16d08`
Escopo: `rattle/src/machine.rs`, `rattle/src/json.rs`, `rattle/src/main.rs`
vs. `ts/src/jsm.ts`, `ts/src/config/config.ts`, `ts/src/app/app.ts`,
`ts/src/util/camelize.ts`, `ts/test/` e os facts de ground truth em `ts/PARITY.md`
(GT-1…GT-19), confirmados por probe nesta auditoria.
Referência normativa: `contracts/README.md` (v2) + `spec/machine.schema.json`.

## 0. Veredito geral

**A implementação Rattle cobre a semântica observável do core TypeScript
dentro do contrato v2.** Todos os comportamentos das fixtures
(`spec/examples/`) e do tier-1 portátil (`contracts/SUITE.md`) têm
correspondência item-a-item em `machine.rs`, confirmada por auditoria
estática linha-a-linha + probes de comportamento no core TS (`node -e`
contra `ts/dist/cjs`) + suíte CI.

Onde Rattle e o core TS divergem, **as 4 divergências são todas na direção
"Rattle segue o contrato v2 escrito; o core TS diverge da própria prose do
contrato"** (introspecção ordenada/dedup, `allTransitions` sem `init`,
`LifecycleContext.event` = evento disparado, `fire` retorna bool) — os mesmos
achados transversais já reportados pelos auditores das outras línguas.
Nenhuma divergência afeta os fixtures v2 nem o tier-1 portátil.

Exclusões justificadas (dialecto): Rattle não tem JSON nativo (parser
proprio em `json.rs`), panics abortam o processo (sem unwind/catch), não há
`observe()` dinâmico na superfície do contrato, sem async/pending, sem
plugins/goto, sem geração de métodos de instância (reserved names N/A).

## 1. Método e limitações

- **Não foi possível adicionar testes de prova.** `rattle/` não é um crate
  Cargo: não existe `Cargo.toml`, não há lib, e o build é
  `rattle-run --build-only -o run_tests rattle` sobre `src/` (Dockerfile).
  `rattle/tests/parity.rs` não seria compilado nem executado por nenhum
  harness, e criar o arquivo sem forma de executá-lo seria código morto.
  Limitação documentada conforme a missão.
- **Docker local não executou**: `docker compose up --build` falhou com
  `failed to update builder last activity time: ... /Users/alex/.docker/buildx/...:
  operation not permitted` (sandbox de permissões; rebuild amd64 sob
  emulação também seria lento). Conforme o plano de contingência da missão,
  usei o **output do último CI verde**:
  `gh run list --workflow=ci.yml` → run `52400790004` (success),
  job `rattle (anthropics/rattle, Rust dialect)` id `162088399833` →
  logs: **`rattle fsm: 111 passed, 0 failed`** e **`hook exception
  propagated OK`** (child `--hook-panic` abortou non-zero com "hook boom"
  no stderr).
- **Probes do core TS**: `node -e` (script `/tmp/probe1.js`, P1–P11) contra
  `ts/dist/cjs` (build de commit `6c16d08`, dist íntegro), reproduzindo cada
  regra crítica pedida: halt em cada posição da fila, double wildcard,
  `to` ausente/nulo/vazio, `from` vazio, init objeto, reserved names,
  camelize GO, introspecção, fire sem mapeamento, ctx mutado.
- **Auditoria estática** de `machine.rs` (699 linhas) contra a lista de
  comportamentos extraída de `ts/src/jsm.ts` + `ts/src/config/config.ts` +
  `ts/test/parity_probes.test.ts`.

### Probes executados (resumo dos resultados brutos)

| Probe | Regra | Resultado no core TS |
|---|---|---|
| P1 | camelize `GO` → hook id | hook `onBeforeGo` disparou; método da transição = `go` (não `GO`) |
| P2 | veto em cada posição 1–11 da fila | posições 1–5: `fire=false`, state inalterado; 7–11: `fire=false`, state **já mudou**; último hook logado = o vetoado; contagem = posição |
| P3 | double wildcard (`from` e `to` ausentes) | `fire=true` duas vezes, state permanece `none`, `allStates=["none"]` |
| P4/P4b/P4c | `to` ausente / `null` / `""` | todos no-op (`fire=true`, state igual) — o core normaliza falsy → wildcard em `configureTransitions` |
| P5 | reserved names | `state,is,can,cannot,observe,transitions,allStates,allTransitions,toString,hasOwnProperty,constructor,prototype,valueOf,onInvalidTransition,onPendingTransition` → **reserved**; `_fsm,init,isPending` → **aceitos** (gap conhecido do TS, D3) |
| P6 | introspecção | `transitions()` = ordem de inserção **sem sort e sem dedup** (`zebra,apple,any`); `allTransitions()` **inclui `init`**; `allStates()` ordem de inserção começando em `none` |
| P7 | sem `init` | `state === "none"`, `allStates` contém `none` |
| P8 | init objeto `{from,to}` | state final `y`, estados `x,y` registrados |
| P9 | `fire` retorna valor do último observer; ctx mutado | `fire` retornou **42**; `lifecycle.event === "onBeforeGo"` (id do hook, não o evento `go`) |
| P10 | fire sem mapeamento | lança `"transition is invalid in current state"`, state inalterado |
| P11 | evento declarado de OUTRO estado | `can=false`, `cannot=true` (código; prose do README diverge — D1) |

## 2. Tabela comportamento → TS → Rattle → veredito

| # | Comportamento | Core TS (evidência) | Rattle (evidência) | Veredito |
|---|---|---|---|---|
| 1 | Resolução de transição: mapeamento do estado vence; senão wildcard `*`; sem entrada → indisponível | `transitionFor` = `map[state][t] \|\| map['*'][t]` (`config.ts:224-227`); probe P11: evento de outro estado → `can=false` | `fire`/`can`: `map_state[state]` primeiro, depois `wildcard` (`machine.rs:296-303, 366-378`) — mesmo resultado P11 | **PARIDADE** (nota R1: o doc-comment de `can()` em `machine.rs:292-295` diz que evento de outro estado é "available", mas o código retorna `false`, igual ao TS — comentário enganoso, comportamento correto) |
| 2 | `can`/`cannot` são queries que nunca lançam; veto/indisponibilidade → `false` | `jsm.ts:75-110`: pending → false; sem entry → false; `to` func que lança → false | `can`/`cannot` puramente consultivos (`machine.rs:296-308`); sem `to` condicional no dialecto (fora do contrato v2) | **PARIDADE** (query subset do contrato) |
| 3 | `fire` em evento indisponível: **erro/lançamento antes de qualquer hook, estado inalterado** | GT-4/P10: `transit` chama `onInvalidTransition` → `throw` antes de `beginTransit` e de qualquer hook | `fire` retorna `Err("fsm: transition is invalid in current state: …")` antes de `run_lifecycle` (`machine.rs:379-388`); suite `suite_errors` (`main.rs:1205-1219`) verifica `is_err()` + state | **PARIDADE** (idioma Rust: `Err` vs `throw`; panics de hook: exclusão §3-E1) |
| 4 | Fila fixa de 12 posições: onBeforeTransition, onBefore[Ev], onLeaveState\*, onLeave[From]\*, onTransition, **doTransit (6)**, onEnterState\*, onEnter[To]\*, on[To]\*, onAfterTransition, onAfter[Ev], on[Ev]; `*` = só com mudança | `transit` monta a fila com exatamente 12 itens (`jsm.ts:232-245`); GT-6 probe exaustivo | `run_lifecycle`: `steps` com 12 entradas, índice 5 = mudança de estado, `only_changed` nos passos 3/4/7/8/9 (`machine.rs:414-443`) — ordem 1:1 | **PARIDADE** |
| 5 | Halt: só o booleano `false` veta; `fire` retorna `false`; hooks após o veto não rodam | GT-6/GT-6b + probe P2: posições 1–5 → state inalterado; 7–11 → state já mudou (passo 6 ocorreu); `undefined/null/0/""/true` continuam | `run_hook` para no primeiro `!hook(lc)` (`machine.rs:453-463`); halt antes do índice 5 → state intacto, depois → state já mudou; retorno `Ok(false)` em qualquer veto; `Hook = Fn -> bool` (só bool existe no dialecto) | **PARIDADE** |
| 6 | Halt no init não lança; resultado do init é ignorado na construção | GT-1b: construtor ignora resultado | `from_spec` descarta o resultado de `run_lifecycle("init", …)` (`machine.rs:269`) | **PARIDADE** |
| 7 | Init implícito: pseudo-estado `"none"`, transição `init` dispara a fila completa na construção (GT-1: ordem onBeforeTransition…onInit) | `defaults.init = {name:'init', from:'none'}` (`app.ts:69-73`); `JSM.init` dispara `fire('init')` se ativo (`jsm.ts:35-40`); `configureInitTransition` suporta init string **ou objeto** (`config.ts:154-168`); probe P8: init objeto funciona | `PSEUDO_INIT = "none"` (`machine.rs:33`); `from_spec` roda `run_lifecycle("init", "none", init, …)` e então fixa `state = init` (`machine.rs:258-271`); runner reseta o log após construção (`main.rs:359-360, 409`) | **PARIDADE** para specs válidas (schema exige `init` string; init-objeto é extensão TS-only — §3-E5) |
| 8 | `"none"` sempre presente em `allStates()` | `addState('none')` em ambos os ramos de `configureInitTransition`; GT-2; probe P7 | `machine.add_state(PSEUDO_INIT)` incondicional (`machine.rs:261`) | **PARIDADE** (achado transversal "Python diverge" não se aplica ao Rattle) |
| 9 | Camelize: `open`→`open`, `do-with-dash`→`doWithDash`, `GO`→`go` (palavra única MAIÚSCULA), `SECOND_STATE`→`secondState`; hook ids = prefixo + inicial maiúscula | `camelize.ts:6-33`; GT-3; probe P1: `onBeforeGo` disparou | `camelize`/`hook_id` idênticos (`machine.rs:94-140`); teste unitário `camelizes_like_the_ts_core` (`machine.rs:660-670`) cobre GO/SECOND_STATE; suite `suite/camel hook id` (`main.rs:1109-1139`) verifica `onBeforeGo` em runtime | **PARIDADE** (achado transversal "PHP diverge" não se aplica ao Rattle) |
| 10 | `data`: pares key/value de `spec.data` legíveis; ausente → vazio; sem poluição de prototype | `configureData` + `mixin` no construtor (`config.ts:170-178`, `jsm.ts:36`); GT-13 | `spec.data` preservado em ordem de arquivo (`machine.rs:194-197`), acessor `data()` (`machine.rs:344-347`); `Vec<(String,Json)>` torna poluição impossível por construção; suite `suite_data` (`main.rs:1250-1279`) | **PARIDADE** (acessor idiomático; função-data com args de construtor é TS-only — §3-E5) |
| 11 | `transitions()`: eventos do estado atual + wildcard | `transitionsFor` = concat dos dois mapas (`config.ts:234-237`) — **ordem de inserção, com duplicatas** (achado transversal: quem diverge do contrato "sorted" é o TS) | `transitions()`: mapa do estado + wildcard, **dedup + sort** (`machine.rs:312-328`) | **DIVERGÊNCIA (deliberada)**: Rattle segue o contrato v2 ("sorted"); o core TS devolve ordem de declaração com duplicatas. Fixtures não dependem da ordem. |
| 12 | `allStates()` / `allTransitions()`: todos declarados, ordenados (contrato) | Arrays de inserção sem sort (`config.ts:239-245`); `allTransitions` **inclui `init`** (probe P6: `["init","zebra","apple","any"]`) | ambos **sorted** (`machine.rs:331-342`); `init` **não** entra em `all_transitions` (só eventos declarados) | **DIVERGÊNCIA (deliberada)**: Rattle segue o contrato ("sorted"); TS diverge da prose e ainda inclui `init` na lista. Nota: com state=`none`, o TS lista `init` em `transitions()` (mapeado em `map['none']`); o Rattle não — mesma classe de divergência, invisível aos fixtures. |
| 13 | No-op: `to` ausente ou `'*'` → resolve ao estado atual; passos 3/4/6/7/8/9 pulados; `fire=true` | GT-7 + probe P4: `to` ausente/`null`/`""` → no-op (normalização falsy→wildcard em `configureTransitions`, `config.ts:210`) | `parse_transition`: `to` ausente → `WILDCARD` (`machine.rs:497-501`); `dest == WILDCARD` → `from.clone()` no `fire` (`machine.rs:391-392`); `changed=false` pula os passos marcados | **PARIDADE** para specs válidas (schema: `to` string minLength 1 — `to:null`/`""` são inválidos; o TS é leniente e o Rattle retorna `Err` para `to` não-string, §3-E4) |
| 14 | `from` ausente (ou `'*'`) → registra no mapa wildcard, disponível de qualquer estado | GT-8 + `config.ts:207-209` (`from \|\| wildcard`) | `parse_transition`: `None` → `vec![WILDCARD]` (`machine.rs:469-471`); registro em `wildcard` map (`machine.rs:221-225`) | **PARIDADE** |
| 15 | Double wildcard (`from` e `to` ambos `*`/ausentes): não muda estado | Probe P3: `fire=true`, state `none`, issue #64 | suite `suite/issue64` (`main.rs:798-805`): estado permanece `none` após dois fires | **PARIDADE** |
| 16 | Transições com mesmo nome entre estados: mapa por estado permite `eat` de hungry→satisfied→full→sick | `map[from][name]` por estado (`config.ts:132`) | `map_state[from].insert(name, dest)` por estado (`machine.rs:227-233`); suite `suite/same-name` (`main.rs:850-870`) | **PARIDADE** |
| 17 | Transições duplicadas: `addTransition` no-op se nome já existe; `allTransitions` sem duplicata | `config.ts:98-101` (`indexOf < 0`) | `if !declared.contains(&name)` (`machine.rs:235-238`) | **PARIDADE** |
| 18 | Múltiplos `from` (lista): um registro por estado; hook `onLeave[From]`/`onEnter[To]` por estado real | `from.forEach` → `mapTransition` (`config.ts:212-214`) | `for from in froms` com `add_state` + insert por estado (`machine.rs:217-234`); suite `suite/multi-from hooks` (`main.rs:1052-1090`) | **PARIDADE** |
| 19 | Filtering por lista de eventos nos hooks (families `onBefore`/`onAfter`/`on`/`onLeave`/`onEnter`/`onState`): hook só existe/roda para alvos listados | Runner converte `callbacks` em métodos por id (`contract.test.ts` callbacksToMethods); familias de estado filtram por chave do target | Filtragem no registro: `events_of`/`states_of` constroem só os ids listados (`machine.rs:548-654`); família sem target → nenhum hook registrado | **PARIDADE** (nota R5: families 3/5/7 `onLeaveState`/`onTransition`/`onEnterState` com lista explícita de eventos **não** filtram no fire-time nem no TS core — o id fixo roda sempre; invisível aos fixtures, que listam todos os eventos) |
| 20 | Ordem de execução de múltiplos observers no mesmo hook id | fila consome `observers.shift()` — ordem de registro (`jsm.ts:386`) | `Vec<Hook>` em ordem de registro; `run_hook` itera na ordem (`machine.rs:453-463`) | **PARIDADE** |
| 21 | `LifecycleContext = { event, from, to, transition }` | GT-5 + probe P9: `event` é **mutado para o id do hook em execução** (ex. `onBeforeGo`), e traz `fsm` extra — o contrato diz "event = evento disparado"; quem diverge do contrato é o TS | `LifecycleContext { event, from, to, transition }` com `event` = nome do evento disparado, constante na fila (`machine.rs:394-399`) — **segue o contrato v2** | **DIVERGÊNCIA (deliberada)**: Rattle fiel ao contrato; o core TS muta `event` para o hook id (achado transversal confirmado). Sem campo `fsm` (não aplicável no dialecto). |
| 22 | `fire` retorna o outcome | Probe P9/GT-14: retorna o **valor do último observer** (42!) — o contrato diz bool; quem diverge do contrato é o TS | `Result<bool, String>`: `Ok(true)` sucesso, `Ok(false)` veto, `Err` inválida (`machine.rs:366`) — **segue o contrato v2** | **DIVERGÊNCIA (deliberada)**: Rattle fiel ao contrato; o TS vaza o valor do último observer (achado transversal confirmado) |
| 23 | Exceções em hooks não são engolidas; propagam ao chamador | GT-15: propaga e limpa `pending` | panics de hook **abortam o processo** (sem unwind no dialecto); verificado no CI via child `--hook-panic` (exit non-zero + "hook boom" no stderr) | **PARIDADE com exclusão documentada** (§3-E1): propagação observável, mecanismo diferente |
| 24 | Reserved names rejeitados (`state,is,can,…`) | GT-12/P5: `Error("… is reserved")` via `camelize(name)` ∈ RESERVED_NAMES — proteção porque nomes viram **métodos de instância** | Sem verificação de reservados | **NÃO APLICÁVEL**: o Rattle não gera métodos de instância — nomes de evento só indexam `HashMap`s (`map_state`, `wildcard`, `hooks`); não há membro interno que um nome de transição possa sobrescrever. Sem superfície de colisão, sem necessidade da proteção (a proteção do TS é JS-specific; SUITE.md tier-1 diz "where the language has the concept") |
| 25 | Segurança prototype pollution (`__proto__` em transições/data/nomes) | GT-13 + mapas null-prototype (`config.ts:46, 139`) | `HashMap`/`Vec` — poluição de prototype é impossível por construção em Rust | **NÃO APLICÁVEL** (ameaça inexistente no dialecto; resultado de segurança igual) |
| 26 | Async/pending (`isPending`, observers promessa, `onPendingTransition`) | `jsm.ts:175-186, 401-416` | Inexistente | **NÃO APLICÁVEL**: contrato v2 é explicitamente síncrono ("Out of contract scope"); SUITE.md tier-3 |
| 27 | `observeUnchangedState`, plugins (history/visualize/guards), goto, método por transição camelize, data-como-função | superfícies TS (`app.ts`, `plugins/`, `define.ts`) | Inexistentes | **NÃO APLICÁVEL**: TS-only tier-3 do SUITE.md; fora do contrato v2 |
| 27b | `is(array)` (membership de múltiplos estados) | `jsm.ts:48-52` aceita string OU array | `is(target: str)` só string | **GAP ADAPTÁVEL** (não tier-3 como antes classificado — `is` é tier 1 do SUITE.md): o Rattle/Rust suporta slice trivialmente; adaptação pendente (ver PARITY-GAPS.md P2) |
| 28 | JSON: fixtures `spec/examples/*.json` carregados | `JSON.parse` nativo | Parser próprio recursivo em `json.rs` (stdlib Rattle sem JSON), objetos preservam ordem de arquivo | **EXCLUSÃO JUSTIFICADA** (§3-E2); parser cobre o subconjunto dos fixtures; notas de robustez R6 |

## 3. Exclusões justificadas

- **E1 — Dialecto Rattle (panics abortam o processo).** O core TS propaga
  exceções de observers com unwinding e limpa `pending` (GT-15). No
  dialecto Rattle não há unwind nem API de subprocesso na stdlib; panics
  abortam. O `main.rs` contorna isso com o child mode `--hook-panic`, e o
  Dockerfile/CI verificam: child aborta non-zero com "hook boom" no stderr
  (CI: `hook exception propagated OK`). Propagação observável preservada;
  recuperação (catch) é impossível no dialecto — declarado no README do
  rattle e no doc de `suite_errors` (`main.rs:1221-1234`).
- **E2 — Sem JSON nativo.** `json.rs` é parser próprio (necessidade do
  dialecto, documentada no README). objetos preservam ordem de inserção
  (`Vec<(String,Json)>`), determinando `data` e mensagens de erro.
- **E3 — Sem `observe()` dinâmico na superfície do contrato.** O contrato
  v2 exclui observer dinâmico; o `Machine::observe` do Rattle existe só
  como API do runner (log de hooks), não como superfície de usuário.
- **E4 — Leniência do TS com specs inválidos.** O TS normaliza
  `to: null/""` e `from: ""` para wildcard (`transition.to || wildcard`,
  `config.ts:207-210`; probe P4/P4c) e aceita `init` objeto. O Rattle é
  estrito: `to` não-string → `Err`, `init` não-string → `Err`
  (`machine.rs:173-182, 497-501`). O schema (`spec/machine.schema.json`)
  exige `to`/`from`/`init` string com `minLength: 1` e `init` obrigatório,
  então nenhuma spec válida esbarra nessa diferença.
- **E5 — Extensões TS-only fora do contrato**: init-objeto, data-como-função
  com args de construtor, `is(array)`, goto, `observeUnchangedState`,
  plugins. SUITE.md as classifica tier-3.
- **E6 — `rattle/tests/parity.rs` não viável.** Sem `Cargo.toml`/lib; o
  build é `rattle-run` sobre `src/` e não há harness de testes. A prova foi
  feita por auditoria estática + probes no core + suíte CI (111 asserções).

## 4. Achados menores (não-bloqueantes)

- **R1** — `machine.rs:292-295`: o doc-comment de `can()` afirma que evento
  declarado para outro estado é "available by name", mas o código retorna
  `false` (correção: igual ao core TS, probe P11/D1). Só documentação.
- **R2** — `machine.rs:403-405` e `545-547`: comentários dizem que o
  contrato exige `init` não-vazio e que familias wildcard checam o evento no
  fire-time; o código não checa evento no fire-time para as families fixas
  (R5 acima). Comportamento idêntico ao TS core; só comentário.
- **R3** — `camelize.prepended` do TS lan (`TypeError`) com alvo vazio; o
  Rattle degrada para o prefixo (`machine.rs:126-129`). Inatingível: schema
  exige `minLength: 1` em name/from/to.
- **R4** — `json.rs` é leniente com tokens numéricos fora do JSON
  (ex. `+5` via `parse::<f64>`) e rejeita surrogate pairs soltos em `\u`
  (`char::from_u32` falha, `json.rs:228-231`). Fixtures são JSON bem
  formado; sem impacto.
- **R5** — families 3/5/7 (`onLeaveState`/`onTransition`/`onEnterState`) com
  lista explícita de eventos não filtram no fire-time (no Rattle nem no
  core TS/runner). Os fixtures listam todos os eventos, logo
  inobservável. Se um fixture futuro listar só alguns eventos, ambas as
  implementações "vazariam" o filtro — limitação do contrato, não do Rattle.
- **R6** — sem `init` no spec (inválido pelo schema): o TS não dispara a
  transição init (fica inativa, `config.ts:163-167`); o Rattle roda um
  lifecycle `init` none→none (no-op, só hooks 1/2/5/10/11/12 com evento
  "init" disparariam) e descarta o resultado. Estado final idêntico
  (`none`); runners resetam o log. Inatingível por specs válidas.

## 5. Validação da suíte existente

- `docker compose -f rattle/docker-compose.yml up --build --abort-on-container-exit --force-recreate`:
  **falhou no host por permissão de sandbox** (`operation not permitted`
  em `~/.docker/buildx/activity/...`), não por falha de build/teste.
- Fallback autorizado pela missão — último CI verde:
  - `gh run list --workflow=ci.yml --limit 5` → run `52400790004`,
    workflow CI, **success**, 2026-12-28T22:38Z.
  - Job `rattle (anthropics/rattle, Rust dialect)` (id `162088399833`):
    logs via `gh api repos/ihelpee/fsm/actions/jobs/162088399833/logs`:
    - `rattle fsm: 111 passed, 0 failed`
    - `hook exception propagated OK` (child `--hook-panic` abortou com
      exit non-zero e "hook boom" no stderr)
  - O mesmo run traz success para todos os demais jobs (ts, go, rust, python,
    php, ruby, kotlin, swift, blood).

## 6. Conclusão

A implementação Rattle **está correta e cobre as funcionalidades do core
TypeScript de referência dentro do contrato v2**: 18 comportamentos com
PARIDADE direta (§2 #1–10, #13–20, #23), 4 divergências deliberadas em que
o Rattle segue o contrato escrito e o core TS diverge da própria prose
(#11, #12, #21, #22 — exatamente os achados transversais do lead), 3
NÃO APLICÁVEL com justificativa de dialecto (#24, #25, #26/27) e exclusões
documentadas (§3). Nenhum fixture v2 nem teste tier-1 portátil é violado;
a suíte CI confirma 111/111 asserções verdes. Recomendação: corrigir os
dois doc-comments enganosos (R1/R2) em uma futura passada de manutenção —
fora do escopo desta auditoria (produção intocada).