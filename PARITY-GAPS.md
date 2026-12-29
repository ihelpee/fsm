# PARITY-GAPS — auditoria transversal de gaps de paridade (10 implementações)

Data: 2026-12-29 · Auditor: subagente `parity-gaps-scan` (delegado pelo lead)
Base: leitura integral de `contracts/README.md` (v2), `contracts/SUITE.md`,
`spec/machine.schema.json` e dos 10 `PARITY.md` (ts, go, rust, python, ruby,
php, kotlin, swift, blood, rattle), com verificação pontual no código das
ports (grep/leitura de `is`, `allStates`, callbacks, reserved names).
**Nenhum código de produção foi alterado. Nenhum commit/push.**

## 0. Regra de classificação (da missão)

- **LIMITAÇÃO DE LINGUAGEM** — aceitável, sem ação (a linguagem não expressa o
  comportamento; a port documentou).
- **ESFORÇO NÃO TOMADO (ação)** — a linguagem toolchain suporta expressar, o
  port documentou como "N/A"/divergência sem justificativa de limitação de
  linguagem.
- **DECISÃO DE DESIGN JÁ TOMADA** — verificada como decisão documentada
  (não como gap silencioso); sem ação além de nota.

Contexto da política (`contracts/SUITE.md`, "Parity principle"): ports devem
ser equivalentes EM COMPORTAMENTO; adaptar o mecanismo é aceitável; nunca skip
silencioso. Tier 1 (portável em toda linguagem) inclui explicitamente:
`is`/`can`/`cannot`/`allStates`/`allTransitions`/`transitions`, wildcards,
no-op, lifecycle de 12 posições, halt, erros, data, **camelization** e
reserved names ("where the language has the concept").

## 1. Tabela principal — comportamento | linguagem | status | classificação | recomendação

### 1.1 `is([...])` — membership por lista (o caso questionado pelo lead)

O core TS aceita `is(string)` **e** `is([...])` (`ts/src/jsm.ts:48-52`,
`ts/test/introspection.test.ts:23-44`). SUITE.md tier 1 lista `is` como
portável. Estado real por porta (verificado no código):

| Linguagem | Implementação atual | Onde está documentado | Classificação | Recomendação |
|---|---|---|---|---|
| ts | `is(string \| array)` — origem | — | referência | — |
| ruby | `is(String \| Array)` — `target.is_a?(Array) ? include? : ==` (`lib/ihelpee_fsm.rb:113`) | tabela #37 PARIDADE | adaptação completa | manter |
| php | `is(string\|array $target)` (`src/Machine.php:158`) | tabela #21 PARIDADE | adaptação completa | manter |
| kotlin | overload `is(targets: List<String>)` (`Machine.kt:155-156`) | D18 **CORRIGIDA** | adaptação completa | manter |
| **go** | `Is(target string)` só string (`fsm.go:440`) | PARITY.md linha "is() com array": **NÃO APLICÁVEL (API TS específica)** | **ESFORÇO NÃO TOMADO** — a justificativa dada não é limitação de linguagem: Go expressa lista trivialmente (variádico `Is(targets ...string)` ou slice); o próprio PARITY.md não invoca limite de linguagem | Adaptar (variádico ou segundo método) ou reclassificar como decisão explícita citando SUITE.md tier 1 |
| **rust** | `is(&self, target: &str)` só string (`src/lib.rs:322`) | PARITY.md #25 "NÃO APLICÁVEL" + cabeçalho `tests/suite.rs` ("multi-state array form is TS-specific") | **ESFORÇO NÃO TOMADO** — Rust expressa com folga (`&[&str]`, overload ou `is_in`); nenhuma limitação de linguagem é alegada | Adaptar (ex.: `is(&[&str])` ou `is_any`) ou reclassificar como decisão documentada |
| **python** | `is_state(target: str)` só string (`ihelpee_fsm/__init__.py:205`) | PARITY.md #19 "PARIDADE PARCIAL" — justificativa: contrato só documenta string | **DECISÃO** (fraca) — Python aceita união `str \| list` sem custo; a decisão é defensável mas não referencia tier 1 | Nota adicional no PARITY.md citando tier 1; adaptação opcional (aceitar `str \| Sequence[str]`) |
| **swift** | `is(_ target: String)` só string | SuiteTests.swift `testIs` "Parity decision" | **DECISÃO** documentada — Swift expressa com overload (`is(_ targets: [String])`) | Nota adicional; adaptação opcional |
| **blood** | `Machine.is(m, target: str)` só string (`fsm.blood:132`) | PARITY.md #47 / §4.6: "N/A — extensão TS; o contrato só pede string" | **DECISÃO documentada, mas frágil**: a linguagem suporta — `Vec<str>` e `.contains` já são usados no próprio `fsm.blood:66`; a justificativa "contrato só pede string" ignora que SUITE.md tier 1 lista `is` como portável e 4 das 10 portas adaptaram | Responder à pergunta do lead: **não há limitação de linguagem**; adaptar (`is` com `Vec<str>` ou `is_any`) ou registrar como decisão consciente com a contraparte tier 1 citada |
| **rattle** | `is(&self, target: &str)` só string (`src/machine.rs:288`) | PARITY.md #27/#E5: agrupado em "TS-only tier-3" | **MISCLASSIFICAÇÃO** — `is` **não** é tier 3; tier 1 lista `is` como portável. A alegação "tier-3 do SUITE.md" é factualmente incorreta | Corrigir a classificação no PARITY.md; avaliar adaptação dentro das capacidades do dialecto Rattle |

**Resumo da pergunta do lead:** Kotlin adaptou (D18 corrigida); Ruby/PHP já
tinham. Blood **tem** `Vec<str>` com `.contains` — a omissão não é limitação
de linguagem, é uma decisão ("o contrato só pede string") que convive mal com
tier 1. Go/Rust documentaram "N/A" **sem** justificativa de linguagem.
Python/Swift documentaram como decisão. Rattle classificou errado como
tier-3. Nenhuma das justificativas dadas é uma limitação de linguagem real.

### 1.2 `can()` durante lifecycle (pending) e reentrância

| Linguagem | Status | Classificação | Recomendação |
|---|---|---|---|
| ts | `can()===false` durante pendência; fire reentrante lança "still in progress" (GT-9) | referência | — |
| **kotlin** | sem flag pending: `can()` responde `true` dentro de hook; fire reentrante aceito e **descartado silenciosamente** (D05/D06) | **ESFORÇO NÃO TOMADO** — o próprio PARITY.md Kotlin o chama "the most consequential Kotlin divergence… a coverage gap rather than an intentional exclusion"; a linguagem suporta (flag `pending` + checagem em `can`/`fire` é trivial) | Implementar pending guard (recomendação #3 do próprio PARITY.md) ou converter em decisão documentada no README ("hooks não devem disparar outros eventos") |
| go | sem pending; PARITY alega "reentrância impossível" — **impreciso**: Go tem closures (`Hook func(lc Lifecycle)`) que podem chamar `m.Fire` durante um hook; o resultado é reentrância real sem diagnóstico | **DECISÃO com justificativa imprecisa** | Corrigir a alegação no PARITY.md (é decisão de design, não impossibilidade) ou adicionar guard |
| demais (rust/python/ruby/php/swift/blood/rattle) | N/A — sem janela pending em engine síncrona de uso único | **LIMITAÇÃO/DECISÃO** — contrato v2 exclui async/pending (tier 3); nenhuma porta alega comportamento contraditório observável além de Kotlin | sem ação |

### 1.3 Introspecção: `allStates()` inclui `'*'` (Swift)

| Linguagem | Status | Classificação | Recomendação |
|---|---|---|---|
| ts | `allStates()` **nunca** inclui `'*'` (o curinga é chave de `map`, não entra em `states`) | referência | — |
| **swift** | `knownStates.insert(Machine.wildcardKey)` (`Machine.swift:120-126`) — `'*'` aparece em `allStates()` | PARITY.md #26 "DIVERGÊNCIA (documentada)", com comentário de código alegando "TS parity: the wildcard pseudo-state is a key of the state map (Config.map['*']), so allStates() lists it" | **ESFORÇO NÃO TOMADO + justificativa factualmente errada**: o array `states` do TS não contém `'*'` (probe dos outros auditores: `to:'*'` → `allStates ['none','a']`, `'*'` nunca adicionado). É divergência de **conteúdo**, não só de ordem, e a port expressa facilmente a exclusão | Corrigir (remover `wildcardKey` de `knownStates`) ou registrar como decisão consciente — mas o comentário atual é enganoso e deve ser reescrito |
| demais | `'*'` nunca em `allStates` (go/rust/python/ruby/php/kotlin/blood/rattle) — paridade de conteúdo | — | sem ação |

### 1.4 Reserved names (segurança tier 1)

| Linguagem | Status | Classificação | Recomendação |
|---|---|---|---|
| ts | rejeita via `camelize(name)` ∈ `RESERVED_NAMES` (GT-12; entrada `_fsm` morta, D3 do ts/PARITY.md) | referência | — |
| blood | **implementa** `is_reserved` comparando `camelize(name)` contra a lista completa (§2.8 CORRIGIDA), incluindo reproduzir as entradas mortas do TS | PARIDADE | sem ação |
| **go** | sem verificação; PARITY.md: "NÃO APLICÁVEL (Go não tem o conceito — sem method generation)" | **DECISÃO com justificativa contestável**: SUITE.md condiciona a "where the language has the concept" (Go de fato não gera métodos — a alegação é honesta), **mas Blood — também spec-driven, sem geração de métodos — implementou**. A precedência mostra que o comportamento é expressável; a alegação de "conceito inexistente" vale só para colisão de *membros*, não para o comportamento observável "nome reservado é rejeitado" | Manter como decisão, mas **alinhar a justificativa** (comparar com a de Blood) ou implementar a rejeição por paridade de comportamento |
| rust/python/php/kotlin/swift/rattle | sem verificação, todas com justificativa "sem dispatch dinâmico / sem namespace de objeto" | **LIMITAÇÃO/DECISÃO coerente** (SUITE.md condiciona) — inconsistência remanescente é só Go-vs-Blood | sem ação além da nota Go acima |

### 1.5 Divergências de contrato já resolvidas a favor das ports (sem ação — confirmar consistência)

Achados transversais confirmados por múltiplos auditores, onde **o core TS
diverge da própria prose do contrato v2** e as ports seguem o contrato
escrito. A política nova ("comportamento, não sintaxe"; README v2 autoriza)
cobre cada caso:

| Comportamento | TS (ground truth histórico) | Ports que seguem o contrato | Classificação |
|---|---|---|---|
| Ordenação/dedup de `transitions()`/`allStates()`/`allTransitions()` | ordem de inserção, com duplicatas | go, rust, python, ruby, php, kotlin, swift, blood, rattle (todas sorted+dedup) | **DECISÃO** — o próprio README v2 diz "ports SHOULD return them sorted and deduplicated"; consistente. O lead já confirmou TS como referência de conteúdo (go/PARITY.md) |
| `fire()` retorna valor do último observer (GT-14) | vaza `42`/`null` | go, rust, python, ruby, php, kotlin, swift, blood, rattle (bool estrito) | **DECISÃO** — README v2 exige bool; divergência intencional documentada no próprio contrato ("Ports that return a strict boolean per this contract are intentional divergences") |
| `LifecycleContext.event` = id do hook (GT-5) vs evento disparado | muta p/ id do hook | go, rust, python, ruby, php, kotlin, swift, rattle (evento estável) | **DECISÃO** — README v2 documenta a divergência como intencional; fixtures não assertam |
| `none` em `allStates` / `init` em `allTransitions` | inclui ambos | go/blood/rattle/swift incluem `none`; python/ruby/kotlin/rust omitem (documentado) | **DECISÃO** — README v2: "ports SHOULD include `none` and MAY omit `init` (document the choice)"; todas documentaram. Nota: as duas metades existem — o contrato cobre as duas, mas a inconsistência entre ports merece decisão do dono |
| Vetar init na construção | TS respeita halt no init (GT-1/estado `none`) | kotlin diverge (D07/D08: atribui estado independentemente do resultado) | **ESFORÇO NÃO TOMADO, baixa prioridade** — edge fora dos fixtures (runner reseta log pós-construção), mas a regra de halt é "MUST stay identical" (SUITE.md); Kotlin expressa (checar o retorno). Anotar como decisão ou corrigir |
| `observe()` multi-observer (append vs replace) | TS append, roda todos em ordem | kotlin substitui (D14) | **ESFORÇO NÃO TOMADO, baixa prioridade** — API fora do contrato (tier 3), mas exposta pela engine; trocar replace por append é trivial |

### 1.6 Limitações de linguagem documentadas (aceitáveis, sem ação)

Verificadas uma a uma contra a política; todas **documentadas com evidência**
(nenhum skip silencioso):

- **Blood FC-1 — hooks sem contexto de lifecycle e veto estático** (PARITY.md
  §2.3, o item "mais consequente"): o contrato v2 exige que cada hook receba
  `{event, from, to, transition}`; hooks Blood são `HookSlot` declarativos e
  não podem ler contexto nem vetar dinamicamente. A linguagem Blood **não
  armazena closures com captura** (evidência: `SKILL.md:127` citado no
  próprio PARITY.md). **LIMITAÇÃO DE LINGUAGEM**, documentada como candidato a
  fork (FC-1, crítico). Ação possível é do dono: fork da linguagem ou
  exceção documentada — já é exceção documentada. Nota: `from`/`to`/`event`
  são strings; *nada* impede o runner deBlood de logar contexto no `Machine`
  (o que `contract.blood` já faz via `fired`) — o que falta é callback com
  captura, que é de fato limitação do sangue.
- **Blood FC-3 — `state` publicamente mutável**: sem property setters na
  linguagem. **LIMITAÇÃO**, documentada.
- **Blood §4.8 — exceção em hook não propaga**: hooks declarativos não podem
  lançar. **LIMITAÇÃO**, documentada. (Tier 1 lista "exceptions in hooks are
  not swallowed" — a Blood não pode falhar nesse requisito porque não há
  exceções de usuário; exceção documentada, aceitável.)
- **Rattle E1 — panics abortam o processo** (sem unwind): propagação
  observável preservada via child mode `--hook-panic` (CI verificado).
  **LIMITAÇÃO DO DIALETO**, documentada.
- **`__proto__`/prototype pollution** (go, rust, python, ruby, php, kotlin,
  swift, blood, rattle): JS-specific; SUITE.md tier 3. **LIMITAÇÃO**, ok.
- **`to` como função / goto** (todas): fora do contrato v2 ("Out of contract
  scope"), schema exige string. **LIMITAÇÃO/ESCOTO**, ok.
- **Async/pending** (todas): contrato síncrono-only. **ESCOTO tier 3**, ok
  (exceção: Kotlin, item 1.2).
- **`data` como função / mutabilidade** (swift snapshot imutável, rust cópia,
  ruby Proc-vs-função, blood/rattle sem construtor com args): contract v2 só
  exige "readable", acessório idiomático. **DECISÃO/LIMITAÇÃO**, documentada.
- **factory/apply, plugins, defineMachine, observeUnchangedState** (todas):
  tier 3 explícito do SUITE.md. **ESCOTO**, ok.
- **Swift #22 — init objeto sem `to` + transição explícita do mesmo nome**:
  não expressável na linguagem de spec Swift (schema v2: `init` string).
  **LIMITAÇÃO**, ok.
- **Init ausente**: ts/go/swift/blood/rattle aceitam (estado `none`);
  python/ruby/kotlin/rust exigem (`init` obrigatório). Schema exige `init`
  (`"required":["init","transitions"]`), então as duas metades são
  defensáveis; cada grupo **documentou** (python #20/#29, ruby D9, kotlin
  D15). **DECISÃO**, ok — mas é mais um cluster de inconsistência
  transversal para o dono do contrato consolidar.
- **`to:''` / `from:[]` / init-sem-`to`**: TS leniente (falsy→wildcard),
  ruby/php/kotlin/rattle estritos (erro), go exige `to` explícito. Todos
  **documentados** (ruby D3/D4, php D4, kotlin D10/D11, rattle E4, go
  exceção #7). Schema proíbe os casos lenientes (`minLength 1`). **DECISÃO**
  (validação mais estrita que o core, coerente com o schema), ok.

### 1.7 Camelization (verificação específica do lead)

Nenhuma port usa esquema alternativo de nomes: **todas** replicam o
`camelize.ts` do TS (verificado nos PARITY.md e correções):

- go: `hookID` idêntico (GT-10) — PARIDADE;
- rust: `camelize`+`hook_id` replicam exatamente (tabela #11) — PARIDADE;
- python: `_camel`+`_cap` verificados lado a lado (#16) — PARIDADE;
- ruby: D1 **CORRIGIDA** (28/12) — camelize verbatim;
- php: D1 **CORRIGIDA** (palavra única MAIÚSCULA) — PARIDADE;
- kotlin: D13 **CORRIGIDA** (cauda lowercased) — PARIDADE;
- swift: `camelize`/`camelizePrepended` idênticos (#13) — PARIDADE;
- blood: §2.4/§2.5 **CORRIGIDAS** — PARIDADE;
- rattle: `camelize`/`hook_id` idênticos (#9, teste unitário + suite) —
  PARIDADE.

**Conclusão:** sem gaps de camelization; todas as divergências originais
foram corrigidas pelas próprias auditorias. Nenhum PARITY.md precisa de nota
adicional neste item.

### 1.8 Achado menor: `spec.callbacks` como no-op (ruby/rust)

`rust/PARITY.md` ("Observação sobre `spec.callbacks`") documenta que
`register_callbacks` no Rust registra apenas hooks **no-op** — os callbacks
do spec não têm efeito observável (comportamento real vem via `observe()`).
Verificado no código: **Ruby faz o mesmo** (`lib/ihelpee_fsm.rb:199-235`,
`noop = ->(_ctx) { nil }`). Não quebra fixtures (o runner registra hooks
reais via `observe()`; os no-ops não vetam), mas a documentação é assimétrica:
o fato está no PARITY.md de rust e **não** no de ruby. **DECISÃO** documentada
implicitamente; recomenda-se uma nota equivalente no `ruby/PARITY.md`.

## 2. Lista priorizada de ações concretas

1. **P1 — Kotlin: pending guard (`can`/`fire` durante lifecycle) — D05/D06.**
   Onde: `kotlin/src/main/kotlin/.../Machine.kt` (`can`, `fire`). Por quê: o
   próprio PARITY.md Kotlin o classifica como coverage gap de tier 1
   (`can`/`cannot` são portáveis), a linguagem suporta (flag + checagem), e é
   a divergência mais consequente de todas as ports (reentrância é
   silenciosamente descartada). Alternativa aceita pela política: converter em
   decisão documentada no README.
2. **P1 — Swift: `allStates()` inclui `'*'` — conteúdo divergente com
   justificativa errada.** Onde: `swift/Sources/IhelpeeFsm/Machine.swift:120-126`
   (`knownStates.insert(Machine.wildcardKey)`). Por quê: TS nunca lista `'*'`
   como estado (evidência: probes go #20, blood #13, php §14); o comentário
   do código alega "TS parity" com base em `Config.map['*']`, o que é falso
   para o array `states`. Corrigir a engine (1 linha) ou reescrever como
   decisão consciente.
3. **P2 — `is([...])` — uniformizar tier 1.** Precedentes: Kotlin (overload
   `List<String>`), Ruby, PHP. Ações: (a) **Go** — adicionar variádico ou
   reescrever a justificativa "N/A (API TS específica)", que não é limitação
   de linguagem; (b) **Rust** — idem (slice/overload); (c) **Blood** — a
   linguagem suporta (`Vec<str>` + `.contains` já usados em `fsm.blood:66`);
   adaptar ou registrar decisão citando tier 1; (d) **Rattle** — corrigir a
   misclassificação "tier-3" (é tier 1) no PARITY.md e avaliar dentro do
   dialecto; (e) **Python/Swift** — notas adicionais citando tier 1 (adaptação
   opcional).
4. **P3 — Go: alinhar a justificativa de reserved names com a precedência de
   Blood** (ou implementar a rejeição). A justificativa atual ("Go não tem o
   conceito") é honesta quanto a colisão de membros, mas Blood prova que o
   comportamento observável é expressável em uma port spec-driven sem method
   generation.
5. **P3 — Kotlin: vetar init na construção (D07/D08) e `observe()` append
   (D14).** Ambos fora dos fixtures, mas a regra de halt é "MUST stay
   identical" e D14 é troca de 1 linha. Decidir: corrigir ou documentar.
6. **P3 — `ruby/PARITY.md`: nota sobre callbacks-noop** (paralelo ao já
   existente no `rust/PARITY.md`).
7. **Para o dono do contrato (não é ação de port):** consolidar os clusters
   de inconsistência transversal já documentados — (a) ordenação/dedup: o
   README diz "sorted" para ports mas o core não ordena (D2 do ts/PARITY.md);
   (b) prosa de `can` em `contracts/README.md:21-23` ("availability is
   per-event-name") contradiz o código, o fixture `traffic-light.json` e 9
   ports (D1 do ts/PARITY.md); (c) schema exige `to`/`from` enquanto o tier 1
   exercita `to` ausente (issue #64) — o schema é mais estrito que o
   comportamento portátil documentado; (d) `none`/`init` em introspecção: as
   duas metades (incluir/omitir) coexistem entre as ports, todas documentadas.

## 3. Consistência dos PARITY.md existentes com a política nova

**Veredito geral: consistentes, com 5 notas adicionais necessárias.**

- **ts** — consistente; D1/D2/D3 são achados de prosa-vs-código do contrato
  (para o dono), não gaps de port. GT-1…GT-20 servem de oracle.
- **go** — consistente (7 exceções justificadas). **Nota necessária:** a
  justificativa de `is()` ("API TS específica") e de reserved names ("Go não
  tem o conceito") precisam de refinamento — nenhuma é limitação de
  linguagem; a primeira ignora tier 1, a segunda colide com a precedência de
  Blood.
- **rust** — consistente; D1–D6 com evidência dos dois lados. **Nota
  necessária:** `is(array)` como "NÃO APLICÁVEL" (e o cabeçalho de suite.rs)
  sem invocação de tier 1.
- **python** — consistente (D1 corrigida, xfail documentando divergências com
  evidência dos dois lados). **Nota necessária:** #19 `is_state` deveria citar
  tier 1 ao lado de "contrato só documenta string".
- **ruby** — consistente (D1/D2 corrigidas). **Nota necessária:** callbacks
  como no-op (§1.8 acima).
- **php** — consistente; D1 corrigida; exclusões todas tier 2/3. Sem nota.
- **kotlin** — consistente e o mais transparente (19 divergências com
  veredito por linha). **Nota necessária:** D05/D06 já se autodenominam
  coverage gap — a política exige decisão explícita (implementar ou
  documentar como decisão, não deixar como gap aberto).
- **swift** — consistente. **Nota necessária:** #26 (`allStates` inclui
  `'*'`) está documentada como decisão, mas a decisão foi tomada com premissa
  factual errada (comentário de código); reescrever.
- **blood** — consistente e exemplar no tratamento de limitações (FC-1…FC-6
  com evidência de onde a linguagem barrou). **Nota necessária:** §4.6
  (`is`) deveria registrar a contraparte tier 1 e o fato de que `Vec<str>`
  existe; §2.3 (hooks sem contexto) é limitação de linguagem genuína
  documentada — manter como exceção, com decisão do dono sobre FC-1.
- **rattle** — consistente. **Nota necessária:** #27/#E5 classificam
  `is(array)` como tier-3; é tier-1 (misclassificação a corrigir).

## 4. Evidência-chave (reprodutível)

```bash
# is() em cada port (verificado nesta auditoria)
grep -n "func (m \*Machine) Is" go/fsm.go            # só string
grep -n "pub fn is" rust/src/lib.rs rattle/src/machine.rs  # só &str
grep -n "def is_state" python/ihelpee_fsm/__init__.py     # só str
grep -n "pub fn Machine.is" blood/fsm.blood                # só str
grep -n "fun \`is\`" kotlin/src/main/kotlin/io/github/ihelpee/fsm/Machine.kt  # 2 overloads
grep -n "public function is" php/src/Machine.php           # string|array
sed -n 113p ruby/lib/ihelpee_fsm.rb                        # String|Array

# Swift allStates inclui '*'
sed -n 120,126p swift/Sources/IhelpeeFsm/Machine.swift     # knownStates.insert(wildcardKey)

# Ruby callbacks = no-op
sed -n 199,235p ruby/lib/ihelpee_fsm.rb                    # noop = ->(_ctx) { nil }

# TS aceita is(array)
sed -n 23,44p ts/test/introspection.test.ts
```

*Relatório gerado pelo auditor `parity-gaps-scan`. Nenhum arquivo além deste
`PARITY-GAPS.md` foi criado ou alterado; nenhum commit/push.*