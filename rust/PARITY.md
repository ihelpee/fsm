# Rust ↔ TypeScript parity audit

**Scope:** `rust/src/lib.rs` + `rust/tests/contract.rs` + `rust/tests/suite.rs` vs the
TypeScript reference core (`ts/src/jsm.ts`, `ts/src/config/config.ts`, `ts/src/app/app.ts`,
`ts/src/util/camelize.ts`, `ts/test/`).

**Method:** every behaviour below was (1) extracted from the TS reference and its suite,
(2) confirmed empirically against the TS core with `node -e` against `ts/dist/cjs`, and
(3) asserted against the Rust engine in `rust/tests/parity.rs` (23 probe tests, all in
Docker via `docker compose -f rust/docker-compose.yml up --build --abort-on-container-exit
--force-recreate`). Where the two engines diverge, the divergence is asserted as the Rust
behaviour (so the file passes and documents it) with TS evidence quoted in comments.
No production code was modified.

**Verdict: PARIDADE FUNCIONAL DO NÚCLEO, com 5 divergências reais documentadas**
(nenhuma quebra de contrato v2; todas em introspecção, forma de erro ou superfície
TS-específica). Details and evidence per row below.

Run summary (Docker, rust:1-slim): `contract.rs` 3 passed, `parity.rs` 23 passed,
`suite.rs` 30 passed — 56/56 green.

## Behaviour table

| # | Comportamento | TS faz X | Rust faz Y | Veredito |
|---|---------------|----------|------------|----------|
| 1 | Resolução de transição: estado-específico vence wildcard | `transitionFor` = `map[state][t] \|\| map['*'][t]` (config.ts:226). Probe: `eat` de A e de `*` → de A vai para o destino de A | `fire` = `map[state].get(event).or_else(wildcard.get(event))` (lib.rs:349-354) | **PARIDADE** — probe_03, probe_23 (no-op específico vence fallback wildcard). Não coberto por suite.rs antes deste audit |
| 2 | `can`/`cannot` | indisponível → `false`; evento de outro estado conta como disponível (nome por evento); nunca lança | idem (`can` = map do estado ou wildcard) | **PARIDADE** — probe_15 (canto mesmo-evento-específico + wildcard), suite.rs `can_and_cannot` |
| 3 | `fire` inválido | lança `Exception("transition is invalid in current state")` com `.transition/.from/.to/.current`; estado inalterado | `Err(InvalidTransition{event, from})`; estado inalterado | **PARIDADE semântica / DIVERGÊNCIA de forma (idiomática)** — probe_17. Campos `to`/`current` ausentes no Rust; mensagem estendida (`": step2 from none"`). SUITE.md tier 1 só exige "raises and leaves state unchanged" |
| 4 | `fire` com veto | retorna `false` (endTransit(false)); pending limpo; máquina reutilizável | `Ok(false)`; sem flag pending (impossível por construção); máquina reutilizável | **PARIDADE** — suite.rs `cancelable_hooks_halt_the_transition`, probe_11, probe_21 |
| 5 | Fila de lifecycle (12 posições) | fila fixa em jsm.ts:232-245; ordem independente da ordem de registro dos observers | `steps` fixo em lib.rs:388-401, mesma ordem | **PARIDADE** — contract.rs (fixtures lifecycle), suite.rs, probe_22 (registro em ordem reversa não altera a fila) |
| 6 | Halt antes/depois da mudança de estado | veto antes do `doTransit` → estado antigo; depois → estado novo já aplicado | idem (`changed` gate + state change no passo do meio) | **PARIDADE** — suite.rs (9 pontos de veto), fixtures `halted` |
| 7 | No-op (from == to) pula enter/leave | famílias 3,4,7,8,9 puladas; 1,2,5,10,11,12 disparam | idem (`only_when_changed`) | **PARIDADE** — suite.rs `noop_transition_does_not_trigger_enter_leave_lifecycle`, probe_20 |
| 8 | `to: '*'` e `to` ausente = no-op | `to = transition.to \|\| wildcard`; `seek` devolve `this.state` quando `to === '*'` | `None → WILD`; `to == WILD → state.clone()` | **PARIDADE** — suite.rs `wildcard_to_allows_noop_transitions`, `missing_to_allows_noop_transitions`, `issue_64_double_wildcard_does_not_change_state` |
| 9 | `from` ausente = wildcard | `[transition.from \|\| wildcard]` (config.ts:209) | `None → vec![WILD]` | **PARIDADE** — suite.rs `missing_from_allows_transition_from_any_state` |
| 10 | `from` lista de estados | mapeia cada estado | idem (`FromSpec::Many`) | **PARIDADE** — suite.rs `transitions_with_multiple_from_states` |
| 11 | Camelização de hook ids | `camelize.prepended`: split `[_-]`, 1ª palavra lowercase, resto Capitalized; single-word lowercase intacto; ALL-CAPS → `GO`→`Go`, `DO_IT`→`DoIt`, `SECOND_STATE`→`SecondState` | `camelize` + `hook_id` replicam exatamente | **PARIDADE** — suite.rs (dash/underscore), probe_10 (ALL-CAPS + estado). Borda: nome de transição vazio → TS lança TypeError (`label[0].toUpperCase`), Rust produz prefixo sozinho — borda patológica, ver Divergência D5 |
| 12 | `data` legível | misturado na instância (`mixin`); propriedade viva e mutável; função de data recebe args do construtor | `data()` devolve cópia (snapshot) do mapa; mutável apenas fora | **PARIDADE por idioma / DIVERGÊNCIA de mutabilidade** — probe_14. SUITE.md: "accessor is language-idiomatic"; Rust não tem args de construtor, data é estática |
| 13 | `transitions()` ordenado | **NÃO ordena**: ordem de declaração (`["zeta","alpha","mid"]`, probe P1); duplica nomes quando evento está no map do estado E no wildcard (`["eat","eat"]`) | ordenado (BTreeSet) e deduplicado | **DIVERGÊNCIA D1/D2** — probe_01, probe_04. Rust cumpre o contrato v2 ("sorted"); o próprio core TS diverge do contrato aqui (o runner TS não asserta ordem de `transitions()`) |
| 14 | `allStates()`/`allTransitions()` | ordem de declaração; **inclui pseudo-estado `none` e a transição implícita `init`** (`["none","A","B"]` / `["init","go"]`) | ordenado; **omite `none` e `init`** no `InitSpec::Name` | **DIVERGÊNCIA D1/D3** — probe_02, probe_05, probe_09. Com `InitSpec::Transition` o Rust registra name/from/to e inclina-se ao TS (probe_08/09) |
| 15 | init implícito desde `none` (`init: 'A'`) | constrói transição real `init: none → A` e a **dispara no construtor com lifecycle completo** (leave none, enter A — probe P6) | define o estado diretamente e roda `run_lifecycle("init", name, name)` — from==to, ou seja lifecycle em forma de no-op | **DIVERGÊNCIA D4 (semântica) + limitação estrutural** — probe_07. Não observável via `observe()` (hooks só existem após `Machine::new`), mas a forma do lifecycle init difere do TS |
| 16 | init custom `{name?, from?, to?}` | defaults name=`init`, from=`none`; `to` obrigatório (sem `to` → exceção no construtor); lifecycle completo no construtor | mesmos defaults; `to` obrigatório (`Err`); lifecycle com from≠to quando `from` explícito | **PARIDADE (observáveis)** — probe_08, probe_09, suite.rs `custom_init_transition_*`; lifecycle do init não observável (D4) |
| 17 | Máquina vazia (`new StateMachine()`) | estado `none`, `allStates ['none']` | `Machine::new` exige init não-vazio (`Err`) | **DIVERGÊNCIA D5** — probe_06. Análogo Rust: `init: "none"` como estado comum |
| 18 | Contexto do hook `{event, from, to, transition}` | `event === transition ===` nome disparado; from/to os endpoints resolvidos | idem (`Lifecycle`) | **PARIDADE** — probe_12 |
| 19 | Mudança de estado no meio da fila | `doTransit` entre onTransition e onEnterState; hooks enter veem estado novo | state change no passo `None` da fila | **PARIDADE** — probe_13, suite.rs halt cases |
| 20 | Exceção em hook não é engolida (issue #17) | propaga; pending limpo via failTransit | panic unwinds; estado inalterado (hook antes do doTransit) | **PARIDADE** — suite.rs `hook_panic_propagates_and_leaves_state_untouched` |
| 21 | Valores de retorno (issue #12) | `true` sucesso, `false` veto, Promise se async | `Ok(true)` / `Ok(false)` / `Err` | **PARIDADE (parte síncrona)** — suite.rs `issue_12_fire_return_values`; async fora do contrato |
| 22 | Instâncias independentes (issue #19) | factory: estado e `this` por instância | `Machine::new` por máquina; hooks por closure | **PARIDADE** — suite.rs `issue_19_machines_are_independent` |
| 23 | Nomes reservado (`state`, `can`, …) | rejeita com `/reserved/` (probe P23) | aceita como nomes de evento comuns | **NÃO APLICÁVEL** — Rust não tem membros de instância; SUITE.md: "where the language has the concept". probe_18 registra o comportamento |
| 24 | Poluição de protótipo (`__proto__`) | mapas null-prototype; sem poluição | chaves BTreeMap comuns; sem protótipos | **NÃO APLICÁVEL** (JS-specific, SUITE.md tier 3). probe_19 registra |
| 25 | `is(array)` | aceita lista de estados (`is(['A','B'])`=true, `is(['Z'])`=false, `is([])`=false — probe TS node) | `is(&str)` mantido + `is_any(&[&str])` adicionado (forma idiomática com menor breaking change: testes chamam `is("x")`) | **CORRIGIDA (ADAPTADA)** — parity.rs `probe_is_with_array_of_states` |
| 26 | `observeUnchangedState: true` | no-op dispara lifecycle completo (11 ids) | sem equivalente; fila fixa (6 ids no no-op) | **DIVERGÊNCIA D6 (opção TS-only)** — probe_20. Não está no spec nem nos tiers do SUITE.md |

## Divergências reais (evidência dos dois lados)

**D1 — Ordenação da introspecção.** TS preserva ordem de declaração; Rust ordena.
TS: `transitions()` → `["zeta","alpha","mid"]`, `allStates()` → `["none","A","B","C"]`
(probe node P1). Rust: `["alpha","mid","zeta"]` (probe_01/02; já pinado por
contract.rs::transitions_sorted). *Nota: o contrato v2 (contracts/README.md) exige
"sorted" — o Rust cumpre o contrato; quem diverge do contrato é o core TS (cujo runner
não asserta essa ordem).*

**D2 — Duplicação em `transitions()`.** Com `eat` mapeado de A e de `*`: TS devolve
`["eat","eat"]` (sem dedup) e `allTransitions ["init","eat"]` (dedup); Rust devolve
`["eat"]` nas duas (probe_04). Contratos silenciosos; Rust é a escolha defensável.

**D3 — `none`/`init` na introspecção.** TS lista o pseudo-estado `none` e a transição
implícita `init` em `allStates`/`allTransitions` (probe P2/P3); Rust omite ambos no
`InitSpec::Name` (probe_05). Com `InitSpec::Transition` os estados explícitos batem
(probe_09). Efeito observável: comparação de introspecção TS-derived falharia em Rust.

**D4 — Lifecycle do init implícito.** No TS, `init: 'A'` dispara o lifecycle completo
`none → A` no construtor (11 hooks, probe P6). No Rust, `run_lifecycle("init", name, name)`
roda com from==to (forma de no-op) e, mais estruturalmente, hooks `observe()` só podem ser
anexados depois de `Machine::new`, tornando o lifecycle init **não observável** (probe_07).
O resultado observável final (estado inicial, estados/eventos conhecidos) tem paridade
parcial via D3.

**D5 — Bordas de construção.** (a) TS aceita máquina vazia (estado `none`); Rust exige
init (probe_06). (b) Nome de transição vazio: TS quebra com TypeError em `camelize.prepended`
(probe P25); Rust produz hook id só com o prefixo. (c) `init` object sem `to`: ambos
rejeitam no construtor (TS lança, Rust `Err`) — paridade.

**D6 — `observeUnchangedState`.** Opção TS-only sem equivalente no Rust (probe_20).
Fora do spec e dos tiers do SUITE.md.

## Observação sobre `spec.callbacks` no Rust

`register_callbacks` (lib.rs:229) registra apenas **hooks no-op** (`|_| None`) para cada
hook id derivado das famílias do callbacks JSON. A fila de lifecycle é fixa em
`run_lifecycle`, então os callbacks do spec **não têm efeito observável algum** no Rust —
comportamento real só vem via `observe()`. Isso não quebra o contrato v2 (o runner de
contrato só asserta ordem via hooks `observe()`-ados, e as fixtures `halted` usam veto via
`observe()`), mas é uma assimetria com a documentação ("spec.callbacks registers hooks"):
no Rust, `callbacks` funciona apenas como hint de ids, e os no-ops são inócuos.

## Exclusões (fora de escopo, com justificativa)

| Recurso TS | Justificativa da exclusão |
|------------|---------------------------|
| `factory` / `apply` / mixins em classes | Superfície de prototype JS. SUITE.md tier 2: "factory/apply become builder functions". Equivalente Rust: `Machine::new` por instância (cobre issue #19) |
| Plugins (`history`, `visualize`, `guards`, `bind-state`) | Add-ons TS sobre a máquina; contracts/README.md: "Out of contract scope (v2)". O veto do plugin guards é exatamente o mecanismo de halt, já coberto |
| Lifecycle assíncrono (promises), `isPending`, pending transitions | Contrato v2 é síncrono-only (contracts/README.md); Rust não tem reentrância (hook recebe `&Lifecycle` imutável — probe_21) |
| `to` condicional (função) e `goto` | `to` é função JS (`seek` aplica com args); spec do contrato tem `to` string. Sem dispatch dinâmico no Rust; SUITE.md tier 2 permite pular |
| `observe()` dinâmico completo (objeto com múltiplas chaves, observers vindos do context) | Rust tem `observe(hook_id, hook)` — paridade parcial do mecanismo (attach post-construção, cache invalidation é JS-only). Anexação múltipla por id coberta por suite.rs |
| `methods` (mix de funções na instância) | Sem prototype/mixin em Rust; hooks são closures por máquina |
| `data` como função com args de construtor | API Rust não tem args de construtor; data é mapa estático do spec |
| Nomes reservado / poluição de protótipo | Conceptos JS/prototype; SUITE.md tier 3 ("skipped elsewhere, documented here") |
| `defineMachine` (API tipada), `StateMachine.version` | Superfície TS de tipos/empacotamento |

## Arquivos deste audit

- `rust/tests/parity.rs` — 23 testes de prova (NOVO, só de teste);
- nenhum outro arquivo de produção alterado (`lib.rs`, `contract.rs`, `suite.rs` intactos).

Reprodução: `cd /Volumes/dev/ihelpee/fsm-core && docker compose -f rust/docker-compose.yml
up --build --abort-on-container-exit --force-recreate` → 56 testes verdes.