# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/ihelpee_fsm'

# -----------------------------------------------------------------------------
# Parity proof tests (audit artifact — DO NOT "fix" the engine here).
#
# Every test documents the observable behaviour of the TypeScript reference
# core (ts/src: jsm.ts, config/config.ts, app/app.ts, util/camelize.ts),
# probed with node against the built core (ts/dist/cjs, node v24), and then
# asserts the same behaviour on the Ruby engine (lib/ihelpee_fsm.rb).
#
# Verdicts:
#   PARIDADE    — Ruby matches the TS reference; test asserts the shared
#                 behaviour.
#   DIVERGÊNCIA — real divergence; the test asserts the ACTUAL Ruby
#                 behaviour (so the suite stays green) and cites the TS
#                 evidence. Full evidence on both sides lives in PARITY.md.
#                 These are documentation tests, NOT approval of the
#                 divergence.
#
# TS probes were run from ts/ with:
#   node -e 'const StateMachine = require("./dist/cjs/index.js").default; ...'
# -----------------------------------------------------------------------------

module ParityHelpers
  M = IhelpeeFsm::Machine

  # Attaches logging hooks for ids and returns [machine, log].
  def logging_machine(spec, ids)
    machine = M.new(spec)
    log = []
    ids.each { |id| machine.observe(id, ->(_ctx) { log << id }) }
    [machine, log]
  end
end

#==============================================================================
# 1. Construction / init
#==============================================================================

class TestParityConstruction < Minitest::Test
  include ParityHelpers

  def test_initial_state_is_the_init_state
    # PARIDADE — TS probe: new StateMachine({init:"green",...}).state === "green"
    machine = M.new('init' => 'green', 'transitions' => [])
    assert_equal 'green', machine.state
  end

  def test_missing_init_raises
    # DIVERGÊNCIA D9 (documented parity decision): TS defaults a missing init
    # to the pseudo-state 'none' (config.ts configureInitTransition:
    # "Use \"none\" as the init state"). Ruby requires init (ArgumentError).
    # The spec schema (spec/machine.schema.json) requires init, so within the
    # contract both behave identically; this asserts Ruby's stricter choice.
    assert_raises(ArgumentError) { M.new('transitions' => []) }
  end

  def test_no_implicit_none_pseudo_state
    # DIVERGÊNCIA D6 (documented): TS probe — allStates() on
    # {init:"green", transitions:[{name:"warn",from:"green",to:"yellow"}]}
    # returns ["none","green","yellow"] (implicit 'none' from defaults.init).
    # Ruby only knows declared states (documented in ihelpee_fsm.rb header).
    machine = M.new(
      'init' => 'green',
      'transitions' => [{ 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' }]
    )
    assert_equal %w[green yellow], machine.all_states
    refute_includes machine.all_states, 'none'
  end

  def test_implicit_init_is_not_a_declared_event
    # DIVERGÊNCIA D6 (documented): TS probe — allTransitions() returns
    # ["init","warn"] and transitions() from 'none' includes "init"
    # (the implicit init is a real mapped transition in TS). Ruby does not
    # list the implicit init among declared events (asserted already in
    # test_suite.rb#test_all_transitions; re-proved here against the TS
    # evidence).
    machine = M.new(
      'init' => 'green',
      'transitions' => [{ 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' }]
    )
    assert_equal %w[warn], machine.all_transitions
    refute_includes machine.all_transitions, 'init'
  end

  def test_custom_init_transition_fires_at_construction
    # PARIDADE — TS probe: {init:{name:"boot",from:"booting",to:"complete"}}
    # yields state "complete", allStates ["booting","complete"],
    # allTransitions ["boot"], transitions []. Ruby matches (test_suite.rb
    # covers the same; re-proved against the node evidence).
    machine = M.new(
      'init' => { 'name' => 'boot', 'from' => 'booting', 'to' => 'complete' },
      'transitions' => []
    )
    assert_equal 'complete', machine.state
    assert_equal %w[booting complete], machine.all_states
    assert_equal %w[boot], machine.all_transitions
    assert_empty machine.transitions
  end

  def test_custom_init_with_only_to_defaults_from_none
    # PARIDADE — TS probe: {init:{name:"boot",to:"A"}} yields state "A",
    # allStates ["none","A","B"], allTransitions ["boot","s1"],
    # transitions ["s1"] (from defaults to 'none', camelize/defaults.init).
    # Ruby matches: init_from defaults to 'none' (ihelpee_fsm.rb line 43).
    machine = M.new(
      'init' => { 'name' => 'boot', 'to' => 'A' },
      'transitions' => [{ 'name' => 's1', 'from' => 'A', 'to' => 'B' }]
    )
    assert_equal 'A', machine.state
    assert_equal %w[A B none], machine.all_states
    assert_equal %w[boot s1], machine.all_transitions
    assert_equal %w[s1], machine.transitions
  end

  def test_halt_during_construction_is_not_expressible
    # DIVERGÊNCIA D11 (mechanism): TS probe — a methods.onBeforeBoot hook
    # returning false halts the custom init at construction and the state
    # stays "booting". In Ruby, observe() only attaches AFTER construction
    # and the callbacks JSON registers no-op hooks (contract v2, README:
    # "runners must reset the hook log after construction"), so a veto at
    # construction cannot be expressed; the custom init always completes.
    machine = M.new(
      'init' => { 'name' => 'boot', 'from' => 'booting', 'to' => 'complete' },
      'transitions' => []
    )
    assert_equal 'complete', machine.state
  end

  def test_instances_are_independent_for_state_and_transitions
    # PARIDADE (intent of TS issue #19): instances do not share state.
    # (Data isolation is a separate, divergent case — see TestParityData.)
    spec = { 'init' => 'A', 'transitions' => [{ 'name' => 's', 'from' => 'A', 'to' => 'B' }] }
    a = M.new(spec)
    b = M.new(spec)
    a.fire('s')
    assert_equal 'B', a.state
    assert_equal 'A', b.state
  end
end

#==============================================================================
# 2. Data
#==============================================================================

class TestParityData < Minitest::Test
  include ParityHelpers

  def test_data_is_readable
    # PARIDADE (contract v2) — TS probe: data {value:42} is readable as an
    # instance property (fsm.value === 42). Ruby exposes the data hash.
    machine = M.new('init' => 'A', 'transitions' => [], 'data' => { 'value' => 42 })
    assert_equal 42, machine.data['value']
  end

  def test_data_defaults_to_empty
    # PARIDADE — TS probe: without data the machine has no data properties;
    # Ruby exposes an empty hash.
    machine = M.new('init' => 'A', 'transitions' => [])
    assert_empty machine.data
  end

  def test_data_mutation_is_visible
    # PARIDADE (intent) — TS mixes data into the instance and hooks can read
    # and mutate it; Ruby's data hash is likewise mutable and visible.
    machine = M.new('init' => 'A', 'transitions' => [], 'data' => { 'n' => 1 })
    machine.data['n'] = 7
    assert_equal 7, machine.data['n']
  end

  def test_data_isolation_between_instances
    # PARIDADE (D2 CORRIGIDA) — TS probe (node v24, ts/dist/cjs): two
    # machines built from the same options object have INDEPENDENT data —
    # `f1.value = 99` leaves `f2.value === 1` and `opts.data.value === 1`,
    # because util/mixin.ts copies each key into the instance. Ruby engine
    # dups the data hash at initialize (ihelpee_fsm.rb, D2 corrigida):
    # mutating one machine no longer leaks into another built from the same
    # spec hash. The TS mixin is SHALLOW, so the Ruby dup is shallow too:
    # nested values are still shared by reference on both engines.
    spec = { 'init' => 'A', 'transitions' => [], 'data' => { 'value' => 1 } }
    m1 = M.new(spec)
    m2 = M.new(spec)
    refute_same m1.data, m2.data, 'each instance owns its data hash'
    m1.data['value'] = 99
    assert_equal 99, m1.data['value']
    assert_equal 1, m2.data['value'], 'mutation must not leak to another instance'
    assert_equal 1, spec['data']['value'], 'the spec hash must stay untouched'
  end

  def test_data_as_function_is_not_evaluated
    # DIVERGÊNCIA D12 (TS-only surface): TS probe — data as a function is
    # evaluated at init (fsm.x === 1 for data: () => ({x:1})). Ruby stores
    # whatever the spec holds; a Proc becomes the data value itself. The
    # contract schema only allows object data, so this is outside the
    # contract; asserted here to pin the actual behaviour.
    machine = M.new('init' => 'A', 'transitions' => [], 'data' => proc { { 'x' => 1 } })
    assert_instance_of Proc, machine.data
  end
end

#==============================================================================
# 3. Wildcards and no-ops
#==============================================================================

class TestParityWildcards < Minitest::Test
  include ParityHelpers

  def test_wildcard_from_allows_transition_from_any_state
    # PARIDADE — ts/test/wildcards.test.ts "wildcard :from" (probed: stop
    # works from stopped/ready/running/paused; transitions() always lists it).
    machine = M.new(
      'init' => 'stopped',
      'transitions' => [
        { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
        { 'name' => 'start', 'from' => 'ready', 'to' => 'running' },
        { 'name' => 'pause', 'from' => 'running', 'to' => 'paused' },
        { 'name' => 'stop', 'from' => '*', 'to' => 'stopped' }
      ]
    )
    assert machine.fire('prepare')
    assert machine.fire('start')
    assert machine.fire('pause')
    assert machine.fire('stop')
    assert_equal 'stopped', machine.state
    assert machine.fire('stop') # stopped -> stopped via wildcard
    assert_equal 'stopped', machine.state
  end

  def test_missing_from_allows_transition_from_any_state
    # PARIDADE — ts/test/wildcards.test.ts "missing :from" (config.ts:
    # [transition.from || wildcard]).
    machine = M.new(
      'init' => 'stopped',
      'transitions' => [
        { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
        { 'name' => 'stop', 'to' => 'stopped' }
      ]
    )
    assert machine.fire('prepare')
    assert machine.fire('stop')
    assert_equal 'stopped', machine.state
    assert_equal %w[prepare stop], machine.transitions
  end

  def test_wildcard_to_allows_noop_transitions
    # PARIDADE — ts/test/wildcards.test.ts "wildcard :to" (jsm.ts seek:
    # to === wildcard returns the current state).
    machine = M.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'stayA', 'from' => 'A', 'to' => '*' },
        { 'name' => 'noop', 'from' => '*', 'to' => '*' },
        { 'name' => 'step', 'from' => 'A', 'to' => 'B' }
      ]
    )
    assert machine.can?('noop')
    assert machine.fire('stayA')
    assert_equal 'A', machine.state
    assert machine.fire('noop')
    assert_equal 'A', machine.state
    assert machine.fire('step')
    assert_equal 'B', machine.state
  end

  def test_missing_to_is_noop_issue_64
    # PARIDADE — TS probe (issue #64): {name:"step", from:"*"} with no `to`
    # keeps state "none" and fire returns true. Ruby: to.nil? -> wildcard.
    machine = M.new('init' => 'none', 'transitions' => [{ 'name' => 'step', 'from' => '*' }])
    assert_equal 'none', machine.state
    assert_equal true, machine.fire('step')
    assert_equal 'none', machine.state
    assert_equal true, machine.fire('step')
    assert_equal 'none', machine.state
  end

  def test_noop_with_multiple_from_states
    # PARIDADE — ts/test/wildcards.test.ts "no-op transitions with multiple
    # from states".
    machine = M.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'step', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'noop1', 'from' => %w[A B] },
        { 'name' => 'noop2', 'from' => '*' },
        { 'name' => 'noop3', 'from' => %w[A B], 'to' => '*' },
        { 'name' => 'noop4', 'from' => '*', 'to' => '*' }
      ]
    )
    %w[noop1 noop2 noop3 noop4].each do |e|
      assert machine.can?(e), "can?(#{e})"
      assert machine.fire(e), "fire(#{e})"
      assert_equal 'A', machine.state
    end
    assert machine.fire('step')
    %w[noop1 noop2 noop3 noop4].each do |e|
      assert machine.fire(e), "fire(#{e}) from B"
      assert_equal 'B', machine.state
    end
  end

  def test_state_specific_mapping_wins_over_wildcard
    # PARIDADE — TS probe: go from "*" -> W and go from "A" -> S; fire from
    # A lands on S (config.ts transitionFor: map[state][t] || map[wildcard][t]).
    machine = M.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'go', 'from' => '*', 'to' => 'W' },
        { 'name' => 'go', 'from' => 'A', 'to' => 'S' }
      ]
    )
    assert machine.fire('go')
    assert_equal 'S', machine.state
  end

  def test_mixed_from_list_with_wildcard
    # PARIDADE — TS probe: from ["A","*"] to "B": fires from A (state-specific
    # entry) and from any other state (wildcard entry).
    machine = M.new('init' => 'A', 'transitions' => [{ 'name' => 'mix', 'from' => %w[A *], 'to' => 'B' }])
    assert machine.fire('mix')
    assert_equal 'B', machine.state
    assert machine.fire('mix') # from B via the wildcard entry: B -> B
    assert_equal 'B', machine.state
  end

  def test_destination_state_never_declared_as_from_is_known
    # PARIDADE — TS probe: {name:"step",from:"none",to:"mystery"} yields
    # allStates ["none","mystery"] (config.ts mapTransition adds `to`).
    machine = M.new('init' => 'none', 'transitions' => [{ 'name' => 'step', 'from' => 'none', 'to' => 'mystery' }])
    assert_includes machine.all_states, 'mystery'
    assert machine.fire('step')
    assert_equal 'mystery', machine.state
  end

  def test_to_nil_is_wildcard_noop
    # PARIDADE — TS probe: to:null is falsy -> wildcard (config.ts
    # `transition.to || wildcard`): can true, fire true, state unchanged,
    # destination not added to states. Ruby: to.nil? -> WILDCARD.
    machine = M.new('init' => 'A', 'transitions' => [{ 'name' => 'x', 'from' => 'A', 'to' => nil }])
    assert machine.can?('x')
    assert_equal true, machine.fire('x')
    assert_equal 'A', machine.state
    refute_includes machine.all_states, nil
  end

  def test_to_empty_string_raises
    # DIVERGÊNCIA D3 — TS probe: to:"" is falsy -> wildcard no-op
    # (can true, fire true, state "A"). Ruby raises ArgumentError
    # ("fsm: transition x: to state is required") — an intentional,
    # documented choice (ihelpee_fsm.rb parity note; test_contract.rb
    # test_invalid_spec requires the error). Documented, not corrected.
    assert_raises(ArgumentError) do
      M.new('init' => 'A', 'transitions' => [{ 'name' => 'x', 'from' => 'A', 'to' => '' }])
    end
  end

  def test_empty_from_list_raises
    # DIVERGÊNCIA D4 — TS probe: from:[] registers NOTHING silently
    # (can("x") false, allTransitions ["init"], no method generated).
    # Ruby raises ArgumentError ("from list is empty"). Stricter-than-TS
    # validation; the schema forbids it (minItems 1), so both reject it
    # within the contract. Asserted to pin the actual behaviour.
    assert_raises(ArgumentError) do
      M.new('init' => 'A', 'transitions' => [{ 'name' => 'x', 'from' => [] }])
    end
  end
end

#==============================================================================
# 4. Transitions
#==============================================================================

class TestParityTransitions < Minitest::Test
  include ParityHelpers

  def test_basic_transition_from_state_to_state
    # PARIDADE — ts/test/transitions.test.ts "basic transition".
    machine = M.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 's1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 's2', 'from' => 'B', 'to' => 'C' }
      ]
    )
    assert machine.fire('s1')
    assert_equal 'B', machine.state
    assert machine.fire('s2')
    assert_equal 'C', machine.state
  end

  def test_multiple_transitions_with_same_name
    # PARIDADE — ts/test/transitions.test.ts "multiple transitions with same
    # name" (mapTransition overwrites map[from][name]).
    machine = M.new(
      'init' => 'hungry',
      'transitions' => [
        { 'name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied' },
        { 'name' => 'eat', 'from' => 'satisfied', 'to' => 'full' },
        { 'name' => 'eat', 'from' => 'full', 'to' => 'sick' }
      ]
    )
    assert machine.fire('eat')
    assert_equal 'satisfied', machine.state
    assert machine.fire('eat')
    assert_equal 'full', machine.state
    assert machine.fire('eat')
    assert_equal 'sick', machine.state
    refute machine.can?('eat')
  end

  def test_transitions_with_multiple_from_states
    # PARIDADE — ts/test/transitions.test.ts "transitions with multiple from
    # states" (config.ts configureTransitions expands from arrays).
    machine = M.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 'start', 'from' => 'none', 'to' => 'green' },
        { 'name' => 'warn', 'from' => %w[green red], 'to' => 'yellow' }
      ]
    )
    refute machine.can?('warn')
    assert machine.fire('start')
    assert machine.can?('warn')
  end

  def test_transitions_sorted_and_deduplicated
    # DIVERGÊNCIA D5 (contract-driven) — TS probe: transitions() returns
    # INSERTION order with duplicates: ["zeta","alpha"] for zeta-then-alpha,
    # and ["go","go"] when one event name maps both from "A" and from "*".
    # Contract v2 (contracts/README.md) requires transitions()/allStates()/
    # allTransitions() SORTED; Ruby sorts (and dedupes via Array#|). Ruby
    # follows the contract; the TS core does not sort. Asserted here.
    machine = M.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'zeta', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'alpha', 'from' => 'A', 'to' => 'C' },
        { 'name' => 'go', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'go', 'from' => '*', 'to' => 'A' }
      ]
    )
    assert_equal %w[alpha go zeta], machine.transitions # sorted, no duplicate
    assert_equal %w[alpha go zeta], machine.all_transitions
  end

  def test_dashed_and_underscored_event_names_fire
    # PARIDADE — ts/test/transitions.test.ts "transition methods with dash
    # or underscore are camelized": TS exposes doWithDash() as a METHOD and
    # camelizes hook ids (onBeforeDoWithDash). Ruby has no dynamic methods
    # (documented parity decision — fire() receives the raw name) but the
    # hook id is now camelized exactly like the TS core (D1 corrigida;
    # TestParityCamelize proves the full hook-id set).
    machine = M.new(
      'init' => 'has-dash',
      'transitions' => [{ 'name' => 'do-with-dash', 'from' => 'has-dash', 'to' => 'has_underscore' }]
    )
    fired = []
    machine.observe('onBeforeDoWithDash', ->(_ctx) { fired << :camelized_id })
    assert machine.fire('do-with-dash')
    assert_equal 'has_underscore', machine.state
    assert_includes fired, :camelized_id
  end

  def test_state_cannot_be_modified_directly
    # PARIDADE (guarantee) — TS: the state setter throws "use transitions
    # to change state" (app.ts). Ruby: state is attr_reader-only; assignment
    # raises NoMethodError. Same guarantee, different mechanism.
    machine = M.new('init' => 'A', 'transitions' => [])
    assert_raises(NoMethodError) { machine.state = 'Z' }
    assert_equal 'A', machine.state
  end
end

#==============================================================================
# 5. Lifecycle (contract v2: the fixed 12-position queue)
#==============================================================================

class TestParityLifecycle < Minitest::Test
  include ParityHelpers

  STEP_SPEC = {
    'init' => 'none',
    'transitions' => [{ 'name' => 'step', 'from' => 'none', 'to' => 'complete' }]
  }.freeze

  # The 11 observable hook ids of the 12-position queue (position 6 is the
  # state change itself, not a hook).
  ALL_IDS = %w[
    onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition
    onEnterState onEnterComplete onComplete onAfterTransition onAfterStep onStep
  ].freeze

  BEFORE_CHANGE = %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition].freeze
  AFTER_CHANGE = %w[onEnterState onEnterComplete onComplete onAfterTransition onAfterStep onStep].freeze

  def test_full_lifecycle_order
    # PARIDADE — TS probe (jsm.ts transit queue): the fired sequence for
    # none->complete via "step" is exactly the 11 ids in queue order:
    # onBeforeTransition, onBeforeStep, onLeaveState, onLeaveNone,
    # onTransition, [state change], onEnterState, onEnterComplete,
    # onComplete, onAfterTransition, onAfterStep, onStep.
    machine, log = logging_machine(STEP_SPEC, ALL_IDS)
    assert machine.fire('step')
    assert_equal ALL_IDS, log
    assert_equal 'complete', machine.state
  end

  def test_queue_has_twelve_positions_with_state_change_in_the_middle
    # PARIDADE — the fixed queue has 12 positions: 5 hooks before the state
    # change, the change itself (doTransit), then 6 hooks after. Proved by
    # the veto matrix below: vetoes at positions 1-5 leave the state at
    # "none"; vetoes at positions 7-12 leave it at "complete".
    BEFORE_CHANGE.each do |veto|
      machine, log = build_veto_machine(veto)
      assert_equal false, machine.fire('step'), "#{veto}: fire must return false"
      assert_equal 'none', machine.state, "#{veto}: state must not change"
      assert_operator log.length, :<, ALL_IDS.length, "#{veto}: later hooks must not run"
    end
    AFTER_CHANGE.each do |veto|
      machine, log = build_veto_machine(veto)
      assert_equal false, machine.fire('step'), "#{veto}: fire must return false"
      assert_equal 'complete', machine.state, "#{veto}: state already changed"
      assert_includes log, veto
    end
  end

  def test_veto_at_on_state_hook_and_on_event_hook_positions
    # PARIDADE — TS probes: veto at onComplete (position 9, on{State})
    # -> fire false, state "complete", only on{State} chain ran up to it;
    # veto at onStep (position 12, on{Event}) -> fire false, state
    # "complete", all 11 hooks ran. Ruby matches exactly.
    machine, log = logging_machine(STEP_SPEC, ALL_IDS)
    machine.observe('onStep', ->(_ctx) { false }) # second onStep hook: vetoes at position 12
    assert_equal false, machine.fire('step')
    assert_equal 'complete', machine.state
    assert_equal ALL_IDS, log # every hook ran, including the vetoing one
  end

  def test_non_false_return_values_do_not_halt
    # PARIDADE — jsm.ts observeEvents halts ONLY on `result === false`
    # (strict). nil/true/other truthy values continue the queue.
    [nil, true, 'false', 0, :halt].each do |value|
      machine = M.new(STEP_SPEC)
      machine.observe('onBeforeTransition', ->(_ctx) { value })
      assert_equal true, machine.fire('step'), "hook returning #{value.inspect} must not halt"
      assert_equal 'complete', machine.state
    end
  end

  def test_noop_transition_skips_enter_leave_hooks
    # PARIDADE — TS probe (ts/test/transitions.test.ts:124): noop none->none
    # fires only onBeforeTransition, onBeforeNoop, onTransition,
    # onAfterTransition, onAfterNoop, onNoop (6 ids); leave/enter skipped
    # because changed == false.
    ids = %w[
      onBeforeTransition onBeforeNoop onLeaveState onLeaveNone onTransition
      onEnterState onEnterNone onNone onAfterTransition onAfterNoop onNoop
    ]
    machine, log = logging_machine(
      { 'init' => 'none', 'transitions' => [{ 'name' => 'noop', 'from' => 'none', 'to' => 'none' }] },
      ids
    )
    assert machine.fire('noop')
    assert_equal 'none', machine.state
    assert_equal %w[onBeforeTransition onBeforeNoop onTransition onAfterTransition onAfterNoop onNoop], log
  end

  def test_lifecycle_hooks_for_multi_from_to_transitions
    # PARIDADE — ts/test/lifecycle.test.ts:739: onLeave uses `from`,
    # onEnter/on{State} use `to`.
    ids = %w[onBeforeTransition onBeforeEat onLeaveState onLeaveHungry onTransition
             onEnterState onEnterSatisfied onAfterTransition onAfterEat]
    machine, log = logging_machine(
      {
        'init' => 'hungry',
        'transitions' => [
          { 'name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied' },
          { 'name' => 'rest', 'from' => %w[satisfied full], 'to' => 'hungry' }
        ]
      },
      ids
    )
    assert machine.fire('eat')
    assert_equal %w[onBeforeTransition onBeforeEat onLeaveState onLeaveHungry onTransition
                    onEnterState onEnterSatisfied onAfterTransition onAfterEat], log
  end

  def test_exception_in_hook_is_not_swallowed
    # PARIDADE — TS issue #17 (jsm.ts failTransit): the exception propagates.
    # Also probed: throwing AFTER the state change (onEnterState) leaves the
    # state changed in both engines ("boom" propagates, state "complete").
    machine = M.new(STEP_SPEC)
    machine.observe('onTransition', ->(_ctx) { raise 'oops' })
    assert_equal 'none', machine.state
    error = assert_raises(RuntimeError) { machine.fire('step') }
    assert_equal 'oops', error.message

    machine = M.new(STEP_SPEC)
    machine.observe('onEnterState', ->(_ctx) { raise 'boom' })
    assert_raises(RuntimeError) { machine.fire('step') }
    assert_equal 'complete', machine.state # state change already happened
  end

  def test_lifecycle_context_shape
    # DIVERGÊNCIA D7 (contract-driven) — TS core context (jsm.ts transit):
    # { transition, from, to, fsm, event } where `event` is REASSIGNED to the
    # hook id ('onBeforeTransition', ...) as the queue advances, plus a live
    # `fsm` reference. Contract v2 README, however, specifies
    # "{ event, from, to, transition } (event/transition = the event being
    # fired)" — Ruby matches the CONTRACT (event = fired event, no fsm ref);
    # the TS core diverges from its own README. Asserted here.
    ctx = nil
    machine = M.new(STEP_SPEC)
    machine.observe('onBeforeStep', ->(c) { ctx = c })
    machine.fire('step')
    assert_equal %w[event from to transition].sort, ctx.keys.sort
    assert_equal 'step', ctx['event']    # the fired event, per contract v2
    assert_equal 'step', ctx['transition']
    assert_equal 'none', ctx['from']
    assert_equal 'complete', ctx['to']
    refute ctx.key?('fsm'), 'Ruby context has no fsm reference (contract v2 shape)'
  end

  private

  def build_veto_machine(veto_id)
    machine = M.new(STEP_SPEC)
    log = []
    ALL_IDS.each do |id|
      machine.observe(id, lambda { |_ctx|
        log << id
        false if id == veto_id
      })
    end
    [machine, log]
  end
end

#==============================================================================
# 6. Introspection and queries
#==============================================================================

class TestParityIntrospection < Minitest::Test
  include ParityHelpers

  TRAFFIC = {
    'init' => 'green',
    'transitions' => [
      { 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' },
      { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
      { 'name' => 'calm', 'from' => 'red', 'to' => 'yellow' },
      { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' }
    ]
  }.freeze

  def test_is_string_and_array
    # PARIDADE — jsm.ts is(): string equality or list membership. TS probe:
    # is("green") true, is(["green","red"]) true, is(["yellow","red"]) false.
    machine = M.new(TRAFFIC)
    assert machine.is('green')
    refute machine.is('yellow')
    assert machine.is(%w[green red])
    refute machine.is(%w[yellow red])
    assert machine.fire('warn')
    assert machine.is(%w[yellow red])
  end

  def test_can_and_cannot_are_negations
    # PARIDADE — ts/test/introspection.test.ts "can & cannot".
    machine = M.new(TRAFFIC)
    assert machine.can?('warn')
    refute machine.can?('panic')
    refute machine.cannot?('warn')
    assert machine.cannot?('panic')
    assert machine.fire('warn')
    refute machine.can?('warn')
    assert machine.can?('panic')
  end

  def test_unknown_event_never_available
    # PARIDADE — TS probe: can("nope") === false on an empty machine.
    machine = M.new('init' => 'a', 'transitions' => [])
    refute machine.can?('nope')
    assert machine.cannot?('nope')
  end

  def test_event_declared_only_for_another_state_is_not_available
    # PARIDADE (contract v2 wording) — TS probe: after moving A->B,
    # can("x") is false because x maps only from A (transitionFor consults
    # map[state] then map[wildcard] only). Ruby: @map[@state] lookup only.
    machine = M.new('init' => 'A', 'transitions' => [{ 'name' => 'x', 'from' => 'A', 'to' => 'B' }])
    assert machine.fire('x')
    refute machine.can?('x')
    assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire('x') }
  end

  def test_transitions_lists_state_specific_plus_wildcard
    # PARIDADE — ts/test/wildcards.test.ts: the wildcard event is always
    # included in transitions(); Ruby: @map[state].keys | @wildcard.keys.
    machine = M.new(
      'init' => 'stopped',
      'transitions' => [
        { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
        { 'name' => 'start', 'from' => 'ready', 'to' => 'running' },
        { 'name' => 'stop', 'from' => '*', 'to' => 'stopped' }
      ]
    )
    assert_equal %w[prepare stop], machine.transitions
    assert machine.fire('prepare')
    assert_equal %w[start stop], machine.transitions
  end
end

#==============================================================================
# 7. Errors
#==============================================================================

class TestParityErrors < Minitest::Test
  include ParityHelpers

  def test_invalid_transition_raises_and_state_unchanged
    # PARIDADE (contract v2: "raises an error and the state must not change")
    # — TS probe: Exception "transition is invalid in current state" with
    # {transition, from, to, current}; state unchanged. Ruby raises
    # InvalidTransition with {event, from_state} (D8: idiomatic error surface,
    # same contract-level behaviour).
    machine = M.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 's1', 'from' => 'none', 'to' => 'A' },
        { 'name' => 's2', 'from' => 'A', 'to' => 'B' }
      ]
    )
    error = assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire('s2') }
    assert_equal 's2', error.event
    assert_equal 'none', error.from_state
    assert_equal 'none', machine.state
  end

  def test_unknown_event_raises_invalid_transition
    # PARIDADE — TS probe: fire("nonexistent") throws Exception
    # "transition is invalid in current state"; state unchanged.
    machine = M.new('init' => 'a', 'transitions' => [])
    assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire('nonexistent') }
    assert_equal 'a', machine.state
  end

  def test_invalid_spec_init_empty_string
    # PARIDADE (Ruby-side strictness within schema) — schema requires
    # minLength 1 for init; Ruby rejects '' and empty hashes.
    assert_raises(ArgumentError) { M.new('init' => '', 'transitions' => []) }
  end

  def test_unknown_callbacks_family_raises
    # Ruby-side extension (no TS equivalent: the TS core has no callbacks
    # JSON — hooks are methods). Asserted to pin behaviour: an unknown
    # family is rejected instead of silently ignored.
    assert_raises(ArgumentError) do
      M.new('init' => 'A', 'transitions' => [], 'callbacks' => { 'onBeforeEverything' => { '*' => 'x' } })
    end
  end
end

#==============================================================================
# 8. Camelization of hook ids (tier 1 portable requirement, SUITE.md)
#==============================================================================

class TestParityCamelize < Minitest::Test
  include ParityHelpers

  def test_hook_ids_are_camelized
    # PARIDADE (D1 CORRIGIDA) — TS probe (node v24, ts/dist/cjs):
    #   event "do-with-dash"   -> onBeforeDoWithDash / onAfterDoWithDash
    #   state "has-dash"       -> onLeaveHasDash
    #   state "has_underscore" -> onEnterHasUnderscore
    # (util/camelize.ts + config.ts; raw ids never fire in TS either.)
    # The Ruby engine now implements camelize() verbatim from
    # ts/src/util/camelize.ts (split on `_-`, first word lowercase,
    # following words capitalized; single all-lowercase word untouched)
    # and builds hook ids with camelize_prepend() = camelize.prepended.
    fired = []
    machine = M.new(
      'init' => 'has-dash',
      'transitions' => [{ 'name' => 'do-with-dash', 'from' => 'has-dash', 'to' => 'has_underscore' }]
    )
    camelized = %w[
      onBeforeDoWithDash onLeaveHasDash onEnterHasUnderscore onAfterDoWithDash
    ]
    camelized.each { |id| machine.observe(id, ->(_ctx) { fired << id }) }
    # raw (non-camelized) ids must NOT fire:
    %w[onBeforeDo-with-dash onLeaveHas-dash onEnterHas_underscore onAfterDo-with-dash]
      .each { |id| machine.observe(id, ->(_ctx) { fired << id }) }
    assert machine.fire('do-with-dash')
    assert_equal 'has_underscore', machine.state
    assert_equal camelized, fired
  end

  def test_uppercase_names_are_camelized
    # PARIDADE (D1 CORRIGIDA) — TS probe (ts/test/lifecycle.test.ts:227):
    # event "GO" from state "FIRST" to "SECOND_STATE" fires onBeforeGo /
    # onLeaveFirst / onEnterSecondState / onAfterGo / onGo — camelize
    # lowercases the first word ("GO" -> "go") and capitalizes following
    # words ("SECOND_STATE" -> "SecondState"). Ruby matches; the raw ids
    # never fire.
    fired = []
    machine = M.new(
      'init' => 'FIRST',
      'transitions' => [{ 'name' => 'GO', 'from' => 'FIRST', 'to' => 'SECOND_STATE' }]
    )
    camelized = %w[onBeforeGo onLeaveFirst onEnterSecondState onAfterGo onGo]
    camelized.each { |id| machine.observe(id, ->(_ctx) { fired << id }) }
    %w[onBeforeGO onEnterSECOND_STATE].each { |id| machine.observe(id, ->(_ctx) { fired << id }) }
    assert machine.fire('GO')
    assert_equal 'SECOND_STATE', machine.state
    assert_equal camelized, fired
  end

  def test_camelize_single_word_and_mixed_case_rules
    # PARIDADE (D1 corrigida — regras de borda, TS probes util/camelize.ts):
    #   camelize("go")          === "go"     (single word, first char already
    #                                            lowercase -> untouched)
    #   camelize("Second-State") === "secondState" (first word lowercased)
    #   camelize("GO")          === "go"     (prepended -> "onBeforeGo")
    # The engine mirrors all three rules.
    machine = M.new(
      'init' => 'a',
      'transitions' => [
        { 'name' => 'go', 'from' => 'a', 'to' => 'b' },
        { 'name' => 'second-state', 'from' => 'b', 'to' => 'c' }
      ]
    )
    fired = []
    # single all-lowercase word: prepended still capitalizes the first char
    %w[onBeforeGo onAfterGo onGo].each { |id| machine.observe(id, ->(_ctx) { fired << id }) }
    assert machine.fire('go')
    assert_equal %w[onBeforeGo onAfterGo onGo], fired

    fired.clear
    # "second-state": first word lowercased, second word capitalized
    machine.observe('onBeforeSecondState', ->(_ctx) { fired << :first_word_lowercased })
    assert machine.fire('second-state')
    assert_equal 'c', machine.state
    assert_includes fired, :first_word_lowercased
  end
end
