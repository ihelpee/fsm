# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/ihelpee_fsm'

# Portable behaviour suite (contracts/SUITE.md tier 1), ported from the
# TypeScript origin suite (ts/test/) to idiomatic Ruby/minitest.
#
# The spec-driven contract fixtures run in test_contract.rb; this file adds
# the generic semantics: wildcards, transitions, lifecycle, introspection,
# errors, data and the tracked issues (#12, #64).
#
# Parity decisions vs the TS origin (shared with the Python port):
# - TS exposes transitions as dynamic methods (fsm.step()); here events are
#   strings passed to fire().
# - The TS 'none' pseudo-state only exists for singleton machines without an
#   explicit init; the spec requires init, so explicit init states are used.
# - Async lifecycle, conditional destinations (to as function), observe()
#   dynamic attachment beyond hook logging, plugins and prototype-pollution
#   guards are TypeScript-only (SUITE.md tier 3) and not ported.
# - Issue #19 (this-binding when applying StateMachine to a custom class)
#   has no equivalent in the spec-driven API; its intent — instances are
#   independent — is covered by the independence test below.

module SuiteHelpers
  # Registers logging hooks for every id and returns the log array. Note:
  # hooks attached here do NOT see the construction-time init transition
  # (the contract README requires runners to reset the hook log after
  # construction); tests that assert init hooks use the callbacks JSON.
  def logging_machine(spec, ids)
    machine = IhelpeeFsm::Machine.new(spec)
    log = []
    ids.each { |id| machine.observe(id, ->(_ctx) { log << id }) }
    [machine, log]
  end

  def traffic_machine
    IhelpeeFsm::Machine.new(
      'init' => 'green',
      'transitions' => [
        { 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' },
        { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
        { 'name' => 'calm', 'from' => 'red', 'to' => 'yellow' },
        { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' }
      ]
    )
  end
end

#-----------------------------------------------------------------------------
# Wildcards (ts/test/wildcards.test.ts)
#-----------------------------------------------------------------------------

class TestSuiteWildcards < Minitest::Test
  include SuiteHelpers

  def test_wildcard_from_allows_transition_from_any_state
    machine = IhelpeeFsm::Machine.new(
      'init' => 'stopped',
      'transitions' => [
        { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
        { 'name' => 'start', 'from' => 'ready', 'to' => 'running' },
        { 'name' => 'resume', 'from' => 'paused', 'to' => 'running' },
        { 'name' => 'pause', 'from' => 'running', 'to' => 'paused' },
        { 'name' => 'stop', 'from' => '*', 'to' => 'stopped' }
      ]
    )

    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('start');   assert_equal 'running', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('start');   assert_equal 'running', machine.state
    assert machine.fire('pause');   assert_equal 'paused', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    # the wildcard transition is always included in available transitions
    assert_equal %w[prepare stop], machine.transitions
    assert machine.fire('prepare')
    assert_equal %w[start stop], machine.transitions
    assert machine.fire('start')
    assert_equal %w[pause stop], machine.transitions
    assert machine.fire('stop')
    assert_equal %w[prepare stop], machine.transitions
  end

  def test_missing_from_allows_transition_from_any_state
    machine = IhelpeeFsm::Machine.new(
      'init' => 'stopped',
      'transitions' => [
        { 'name' => 'prepare', 'from' => 'stopped', 'to' => 'ready' },
        { 'name' => 'start', 'from' => 'ready', 'to' => 'running' },
        { 'name' => 'resume', 'from' => 'paused', 'to' => 'running' },
        { 'name' => 'pause', 'from' => 'running', 'to' => 'paused' },
        { 'name' => 'stop', 'to' => 'stopped' } # any from state
      ]
    )

    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('start');   assert_equal 'running', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    assert machine.fire('prepare'); assert_equal 'ready', machine.state
    assert machine.fire('start');   assert_equal 'running', machine.state
    assert machine.fire('pause');   assert_equal 'paused', machine.state
    assert machine.fire('stop');    assert_equal 'stopped', machine.state

    assert_equal %w[prepare stop], machine.transitions
    assert machine.fire('prepare')
    assert_equal %w[start stop], machine.transitions
    assert machine.fire('start')
    assert_equal %w[pause stop], machine.transitions
    assert machine.fire('stop')
    assert_equal %w[prepare stop], machine.transitions
  end

  def test_wildcard_from_reaches_state_never_declared_as_from
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [
        # 'mystery' is only ever declared in :to, never in :from
        { 'name' => 'step', 'from' => 'none', 'to' => 'mystery' },
        { 'name' => 'other', 'from' => '*', 'to' => 'complete' }
      ]
    )

    assert_equal 'none', machine.state
    assert machine.can?('step')
    assert machine.can?('other')

    assert machine.fire('step')

    assert_equal 'mystery', machine.state
    refute machine.can?('step')
    assert machine.can?('other')
  end

  def test_wildcard_to_allows_noop_transitions
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'stayA', 'from' => 'A', 'to' => '*' },
        { 'name' => 'stayB', 'from' => 'B', 'to' => '*' },
        { 'name' => 'noop', 'from' => '*', 'to' => '*' },
        { 'name' => 'step', 'from' => 'A', 'to' => 'B' }
      ]
    )

    assert_equal 'A', machine.state
    assert machine.can?('noop')
    assert machine.can?('step')
    assert machine.can?('stayA')
    refute machine.can?('stayB')

    assert machine.fire('stayA'); assert_equal 'A', machine.state
    assert machine.fire('noop');  assert_equal 'A', machine.state

    assert machine.fire('step')

    assert_equal 'B', machine.state
    assert machine.can?('noop')
    refute machine.can?('step')
    refute machine.can?('stayA')
    assert machine.can?('stayB')

    assert machine.fire('stayB'); assert_equal 'B', machine.state
    assert machine.fire('noop');  assert_equal 'B', machine.state
  end

  def test_noop_with_multiple_from_states
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'step', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'noop1', 'from' => %w[A B] },        # no-op
        { 'name' => 'noop2', 'from' => '*' },            # no-op
        { 'name' => 'noop3', 'from' => %w[A B], 'to' => '*' },
        { 'name' => 'noop4', 'from' => '*', 'to' => '*' }
      ]
    )

    assert_equal 'A', machine.state
    %w[step noop1 noop2 noop3 noop4].each { |e| assert machine.can?(e) }

    %w[noop1 noop2 noop3 noop4].each { |e| assert machine.fire(e); assert_equal 'A', machine.state }

    assert machine.fire('step')
    assert_equal 'B', machine.state
    refute machine.can?('step')
    %w[noop1 noop2 noop3 noop4].each { |e| assert machine.can?(e) }

    %w[noop1 noop2 noop3 noop4].each { |e| assert machine.fire(e); assert_equal 'B', machine.state }
  end

  def test_double_wildcard_noop_does_not_change_state
    # github issue #64: `{ name: 'step', from: '*' }` (no `to` either)
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 'step', 'from' => '*' }
      ]
    )

    assert_equal 'none', machine.state

    assert machine.fire('step'); assert_equal 'none', machine.state
    assert machine.fire('step'); assert_equal 'none', machine.state
  end
end

#-----------------------------------------------------------------------------
# Transitions (ts/test/transitions.test.ts, synchronous part)
#-----------------------------------------------------------------------------

class TestSuiteTransitions < Minitest::Test
  include SuiteHelpers

  def test_basic_transition_from_state_to_state
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'step1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'step2', 'from' => 'B', 'to' => 'C' },
        { 'name' => 'step3', 'from' => 'C', 'to' => 'D' }
      ]
    )

    assert_equal 'A', machine.state
    assert machine.fire('step1'); assert_equal 'B', machine.state
    assert machine.fire('step2'); assert_equal 'C', machine.state
    assert machine.fire('step3'); assert_equal 'D', machine.state
  end

  def test_multiple_transitions_with_same_name
    machine = IhelpeeFsm::Machine.new(
      'init' => 'hungry',
      'transitions' => [
        { 'name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied' },
        { 'name' => 'eat', 'from' => 'satisfied', 'to' => 'full' },
        { 'name' => 'eat', 'from' => 'full', 'to' => 'sick' },
        { 'name' => 'rest', 'from' => '*', 'to' => 'hungry' }
      ]
    )

    assert_equal 'hungry', machine.state
    assert machine.can?('eat')
    assert machine.can?('rest')

    assert machine.fire('eat')
    assert_equal 'satisfied', machine.state
    assert machine.can?('eat')
    assert machine.can?('rest')

    assert machine.fire('eat')
    assert_equal 'full', machine.state

    assert machine.fire('eat')
    assert_equal 'sick', machine.state
    refute machine.can?('eat')
    assert machine.can?('rest')

    assert machine.fire('rest')
    assert_equal 'hungry', machine.state
    assert machine.can?('eat')
  end

  def test_transitions_with_multiple_from_states
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 'start', 'from' => 'none', 'to' => 'green' },
        { 'name' => 'warn', 'from' => %w[green red], 'to' => 'yellow' },
        { 'name' => 'panic', 'from' => %w[green yellow], 'to' => 'red' },
        { 'name' => 'clear', 'from' => %w[red yellow], 'to' => 'green' }
      ]
    )

    assert_equal %w[green none red yellow], machine.all_states
    assert_equal %w[clear panic start warn], machine.all_transitions

    assert_equal 'none', machine.state
    assert machine.can?('start')
    refute machine.can?('warn')
    refute machine.can?('panic')
    refute machine.can?('clear')
    assert_equal %w[start], machine.transitions

    assert machine.fire('start')
    assert_equal 'green', machine.state
    assert_equal %w[panic warn], machine.transitions

    assert machine.fire('warn')
    assert_equal 'yellow', machine.state
    assert_equal %w[clear panic], machine.transitions

    assert machine.fire('panic')
    assert_equal 'red', machine.state
    assert_equal %w[clear warn], machine.transitions

    assert machine.fire('clear')
    assert_equal 'green', machine.state
    assert_equal %w[panic warn], machine.transitions
  end

  def test_noop_transition_does_not_trigger_enter_leave_lifecycle
    ids = %w[
      onBeforeTransition onBeforeNoop onLeaveState onLeaveNone
      onTransition onEnterState onEnterNone onNone
      onAfterTransition onAfterNoop onNoop
    ]
    machine, log = logging_machine(
      {
        'init' => 'none',
        'transitions' => [{ 'name' => 'noop', 'from' => 'none', 'to' => 'none' }],
      },
      ids
    )

    assert_equal 'none', machine.state
    assert_empty log # construction ran the implicit init, logging only started now

    assert machine.fire('noop')

    assert_equal 'none', machine.state
    assert_equal %w[onBeforeTransition onBeforeNoop onTransition onAfterTransition onAfterNoop onNoop], log
  end
end

#-----------------------------------------------------------------------------
# Lifecycle (ts/test/lifecycle.test.ts, synchronous part)
#-----------------------------------------------------------------------------

class TestSuiteLifecycle < Minitest::Test
  include SuiteHelpers

  # The cancelable-hooks case: each hook id vetoes at its own turn.
  CANCELABLE_IDS = %w[
    onBeforeTransition onBeforeStep onLeaveState onLeaveNone
    onTransition onEnterState onEnterNone onEnterComplete
    onAfterTransition onAfterStep
  ].freeze

  def build_cancelable(veto_id)
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [{ 'name' => 'step', 'from' => 'none', 'to' => 'complete' }]
    )
    log = []
    CANCELABLE_IDS.each do |hook_id|
      machine.observe(hook_id, lambda { |_ctx|
        log << hook_id
        false if hook_id == veto_id
      })
    end
    [machine, log, veto_id]
  end

  def test_lifecycle_events_are_cancelable
    # veto before the state change: state stays put; veto after the state
    # change step: the state has already changed (contract v2 halt semantics).
    expectations = {
      'onBeforeTransition' => ['none', %w[onBeforeTransition]],
      'onBeforeStep' => ['none', %w[onBeforeTransition onBeforeStep]],
      'onLeaveState' => ['none', %w[onBeforeTransition onBeforeStep onLeaveState]],
      'onLeaveNone' => ['none', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone]],
      'onTransition' => ['none', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition]],
      'onEnterState' => ['complete', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition onEnterState]],
      'onEnterComplete' => ['complete', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition onEnterState onEnterComplete]],
      'onAfterTransition' => ['complete', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition onEnterState onEnterComplete onAfterTransition]],
      'onAfterStep' => ['complete', %w[onBeforeTransition onBeforeStep onLeaveState onLeaveNone onTransition onEnterState onEnterComplete onAfterTransition onAfterStep]]
    }

    expectations.each do |veto_id, (expected_state, expected_log)|
      machine, log, _ = build_cancelable(veto_id)
      assert_equal false, machine.fire('step'), "#{veto_id}: fire should return false"
      assert_equal expected_state, machine.state, "#{veto_id}: state"
      assert_equal expected_log, log, "#{veto_id}: hooks run before the veto"
    end
  end

  def test_hooks_do_not_fire_on_noop_transition
    ids = %w[
      onBeforeTransition onBeforeNoop onLeaveState onLeaveNone
      onTransition onEnterState onEnterNone onNone
      onAfterTransition onAfterNoop onNoop
      onBeforeReal onEnterComplete onComplete
      onAfterReal onReal
    ]
    machine, log = logging_machine(
      {
        'init' => 'none',
        'transitions' => [
          { 'name' => 'noop', 'from' => 'none', 'to' => 'none' },
          { 'name' => 'real', 'from' => 'none', 'to' => 'complete' }
        ]
      },
      ids.uniq
    )

    assert machine.fire('noop')
    assert_equal 'none', machine.state
    assert_equal %w[onBeforeTransition onBeforeNoop onTransition onAfterTransition onAfterNoop onNoop], log

    log.clear
    assert machine.fire('real')
    assert_equal 'complete', machine.state
    assert_equal %w[
      onBeforeTransition onBeforeReal onLeaveState onLeaveNone onTransition
      onEnterState onEnterComplete onComplete onAfterTransition onAfterReal onReal
    ], log
  end

  def test_custom_init_transition
    ids = %w[
      onBeforeTransition onBeforeBoot onLeaveState onLeaveBooting
      onTransition onEnterState onEnterComplete onAfterTransition onAfterBoot
    ]
    # construction fires the custom init transition; assert its observable
    # effects (state, declared states/events, available transitions). The
    # hook order for the custom init is covered by the contract fixtures
    # (the callbacks JSON registers no-op hooks at construction time, while
    # observe() only attaches afterwards — contract v2, README: runners
    # reset the hook log after construction).
    machine = IhelpeeFsm::Machine.new(
      'init' => { 'name' => 'boot', 'from' => 'booting', 'to' => 'complete' },
      'transitions' => []
    )

    assert_equal 'complete', machine.state
    assert_equal %w[booting complete], machine.all_states
    assert_equal %w[boot], machine.all_transitions
    assert_empty machine.transitions
    refute machine.can?('boot')
  end

  def test_custom_init_transition_with_only_to
    # TS construction.test.ts: init { name: 'boot', to: 'A' } — from defaults
    # to the pseudo-state 'none'.
    machine = IhelpeeFsm::Machine.new(
      'init' => { 'name' => 'boot', 'to' => 'A' },
      'transitions' => [
        { 'name' => 'step1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'step2', 'from' => 'B', 'to' => 'C' }
      ]
    )

    assert_equal 'A', machine.state
    assert_equal %w[A B C none], machine.all_states
    assert_equal %w[boot step1 step2], machine.all_transitions
    assert_equal %w[step1], machine.transitions
  end

  def test_lifecycle_events_for_transitions_with_multiple_from_or_to_states
    ids = %w[
      onBeforeTransition onBeforeEat onBeforeRest onLeaveState
      onLeaveHungry onLeaveSatisfied onLeaveFull onTransition
      onEnterState onEnterHungry onEnterSatisfied onEnterFull
      onAfterTransition onAfterEat onAfterRest
    ]
    machine, log = logging_machine(
      {
        'init' => 'hungry',
        'transitions' => [
          { 'name' => 'eat', 'from' => 'hungry', 'to' => 'satisfied' },
          { 'name' => 'eat', 'from' => 'satisfied', 'to' => 'full' },
          { 'name' => 'rest', 'from' => %w[satisfied full], 'to' => 'hungry' }
        ]
      },
      ids
    )

    assert_equal 'hungry', machine.state
    log.clear # construction ran the implicit init; start fresh

    assert machine.fire('eat')
    assert_equal 'satisfied', machine.state
    assert_equal %w[
      onBeforeTransition onBeforeEat onLeaveState onLeaveHungry onTransition
      onEnterState onEnterSatisfied onAfterTransition onAfterEat
    ], log

    log.clear
    assert machine.fire('eat')
    assert_equal 'full', machine.state
    assert_equal %w[
      onBeforeTransition onBeforeEat onLeaveState onLeaveSatisfied onTransition
      onEnterState onEnterFull onAfterTransition onAfterEat
    ], log

    log.clear
    assert machine.fire('rest')
    assert_equal 'hungry', machine.state
    assert_equal %w[
      onBeforeTransition onBeforeRest onLeaveState onLeaveFull onTransition
      onEnterState onEnterHungry onAfterTransition onAfterRest
    ], log
  end
end

#-----------------------------------------------------------------------------
# Introspection (ts/test/introspection.test.ts)
#-----------------------------------------------------------------------------

class TestSuiteIntrospection < Minitest::Test
  include SuiteHelpers

  def test_is
    machine = traffic_machine

    assert_equal 'green', machine.state
    assert machine.is('green')
    refute machine.is('yellow')
    assert machine.is(['green', 'red'])
    refute machine.is(%w[yellow red])

    assert machine.fire('warn')
    assert_equal 'yellow', machine.state
    refute machine.is('green')
    assert machine.is('yellow')
    refute machine.is(%w[green red])
    assert machine.is(%w[yellow red])
  end

  def test_can_and_cannot
    machine = traffic_machine

    assert_equal 'green', machine.state
    assert machine.can?('warn')
    refute machine.can?('panic')
    refute machine.can?('calm')
    refute machine.cannot?('warn')
    assert machine.cannot?('panic')
    assert machine.cannot?('calm')

    assert machine.fire('warn')
    assert_equal 'yellow', machine.state
    refute machine.can?('warn')
    assert machine.can?('panic')
    refute machine.can?('calm')
    assert machine.cannot?('warn')
    refute machine.cannot?('panic')
    assert machine.cannot?('calm')

    assert machine.fire('panic')
    assert_equal 'red', machine.state
    refute machine.can?('warn')
    refute machine.can?('panic')
    assert machine.can?('calm')
    assert machine.cannot?('warn')
    assert machine.cannot?('panic')
    refute machine.cannot?('calm')

    # unknown events never crash a query
    refute machine.can?('jibber')
    assert machine.cannot?('jabber')
  end

  def test_all_states
    machine = IhelpeeFsm::Machine.new(
      'init' => 'green',
      'transitions' => [
        { 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' },
        { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
        { 'name' => 'calm', 'from' => 'red', 'to' => 'yellow' },
        { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' },
        { 'name' => 'finish', 'from' => 'green', 'to' => 'done' }
      ]
    )

    # Ruby parity: only states declared in the spec are known (no implicit
    # 'none' pseudo-state, which is a TypeScript-core default).
    assert_equal %w[done green red yellow], machine.all_states
  end

  def test_all_transitions
    machine = IhelpeeFsm::Machine.new(
      'init' => 'green',
      'transitions' => [
        { 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' },
        { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
        { 'name' => 'calm', 'from' => 'red', 'to' => 'yellow' },
        { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' },
        { 'name' => 'finish', 'from' => 'green', 'to' => 'done' }
      ]
    )

    # Ruby parity: the implicit init transition is not a declared event,
    # so it does not appear in all_transitions (unlike the TS core).
    assert_equal %w[calm clear finish panic warn], machine.all_transitions
  end

  def test_valid_transitions_sorted
    machine = IhelpeeFsm::Machine.new(
      'init' => 'green',
      'transitions' => [
        { 'name' => 'warn', 'from' => 'green', 'to' => 'yellow' },
        { 'name' => 'panic', 'from' => 'yellow', 'to' => 'red' },
        { 'name' => 'calm', 'from' => 'red', 'to' => 'yellow' },
        { 'name' => 'clear', 'from' => 'yellow', 'to' => 'green' },
        { 'name' => 'finish', 'from' => 'green', 'to' => 'done' }
      ]
    )

    assert_equal 'green', machine.state
    assert_equal %w[finish warn], machine.transitions

    assert machine.fire('warn')
    assert_equal 'yellow', machine.state
    assert_equal %w[clear panic], machine.transitions

    assert machine.fire('panic')
    assert_equal 'red', machine.state
    assert_equal %w[calm], machine.transitions

    assert machine.fire('calm')
    assert_equal 'yellow', machine.state
    assert_equal %w[clear panic], machine.transitions

    assert machine.fire('clear')
    assert_equal 'green', machine.state
    assert_equal %w[finish warn], machine.transitions

    assert machine.fire('finish')
    assert_equal 'done', machine.state
    assert_empty machine.transitions
  end
end

#-----------------------------------------------------------------------------
# Errors (ts/test/errors.test.ts, portable part)
#-----------------------------------------------------------------------------

class TestSuiteErrors < Minitest::Test
  include SuiteHelpers

  def test_invalid_transition_raises_and_state_is_unchanged
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 'step1', 'from' => 'none', 'to' => 'A' },
        { 'name' => 'step2', 'from' => 'A', 'to' => 'B' }
      ]
    )

    assert_equal 'none', machine.state
    assert machine.can?('step1')
    refute machine.can?('step2')

    error = assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire('step2') }
    assert_equal 'step2', error.event
    assert_equal 'none', error.from_state
    assert_equal 'none', machine.state
  end

  def test_unknown_event_raises_invalid_transition
    machine = IhelpeeFsm::Machine.new('init' => 'a', 'transitions' => [])

    assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire('nonexistent') }
    assert_equal 'a', machine.state
  end

  def test_exceptions_in_hooks_are_not_swallowed
    # github issue #17
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [{ 'name' => 'step', 'from' => 'none', 'to' => 'complete' }],
    )
    machine.observe('onTransition', ->(_ctx) { raise 'oops' })

    assert_equal 'none', machine.state
    error = assert_raises(RuntimeError) { machine.fire('step') }
    assert_equal 'oops', error.message
  end
end

#-----------------------------------------------------------------------------
# Data (ts/test/construction.test.ts, custom data part)
#-----------------------------------------------------------------------------

class TestSuiteData < Minitest::Test
  include SuiteHelpers

  def test_data_is_mixed_into_the_machine
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'step1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'step2', 'from' => 'B', 'to' => 'C' }
      ],
      'data' => { 'value' => 42 }
    )

    assert_equal 'A', machine.state
    assert_equal 42, machine.data['value']
    assert_equal 'A - 42', "#{machine.state} - #{machine.data['value']}"

    assert machine.fire('step1')
    assert_equal 'B', machine.state
    assert_equal 42, machine.data['value']
    assert_equal 'B - 42', "#{machine.state} - #{machine.data['value']}"

    # data stays mutable, like the TS core's mixed-in instance properties
    machine.data['value'] = 99
    assert_equal 99, machine.data['value']
    assert_equal 'B - 99', "#{machine.state} - #{machine.data['value']}"
  end

  def test_data_defaults_to_empty_hash
    machine = IhelpeeFsm::Machine.new('init' => 'a', 'transitions' => [])
    assert_empty machine.data
  end
end

#-----------------------------------------------------------------------------
# Construction (ts/test/construction.test.ts, non-factory part)
#-----------------------------------------------------------------------------

class TestSuiteConstruction < Minitest::Test
  include SuiteHelpers

  def test_construction_requires_init_state
    # Ruby parity: without `init` the spec requires a state; the TS core
    # falls back to the 'none' pseudo-state. Tests must declare 'init' or
    # 'none' explicitly.
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [
        { 'name' => 'init', 'from' => 'none', 'to' => 'A' },
        { 'name' => 'step1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'step2', 'from' => 'B', 'to' => 'C' }
      ]
    )

    assert_equal 'none', machine.state
    assert_equal %w[A B C none], machine.all_states
    assert_equal %w[init step1 step2], machine.all_transitions
    assert_equal %w[init], machine.transitions

    assert_raises(ArgumentError) do
      IhelpeeFsm::Machine.new('transitions' => [{ 'name' => 'x', 'from' => 'a', 'to' => 'b' }])
    end
  end

  def test_construction_with_init_state
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'step1', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'step2', 'from' => 'B', 'to' => 'C' }
      ]
    )

    assert_equal 'A', machine.state
    assert_equal %w[A B C], machine.all_states
    assert_equal %w[step1 step2], machine.all_transitions
    assert_equal %w[step1], machine.transitions
  end

  # (the "transition named init" case is covered above: an explicit event
  # named 'init' from 'none' is fired at construction like any other)

  def test_instances_are_independent
    # intent of github issue #19: state and data are per-instance
    spec = { 'init' => 'A', 'transitions' => [{ 'name' => 'step1', 'from' => 'A', 'to' => 'B' }] }
    machines = Array.new(3) { IhelpeeFsm::Machine.new(spec) }

    machines.each { |m| assert_equal 'A', m.state }

    machines[1].fire('step1')

    assert_equal 'A', machines[0].state
    assert_equal 'B', machines[1].state
    assert_equal 'A', machines[2].state

    assert_equal %w[step1], machines[0].transitions
    assert_empty machines[1].transitions
    assert_equal %w[step1], machines[2].transitions
  end
end

#-----------------------------------------------------------------------------
# Issues (#12, #64 — see TestSuiteWildcards for #64)
#-----------------------------------------------------------------------------

class TestSuiteIssues < Minitest::Test
  include SuiteHelpers

  def test_issue_12_transition_return_values
    # synchronous parity of github issue #12: a completed transition returns
    # true, a halted transition returns false. (The async branch of the
    # original issue is TypeScript-only: the contract is synchronous.)
    machine = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [
        { 'name' => 'plain', 'from' => 'A', 'to' => 'B' },
        { 'name' => 'cancelled', 'from' => 'A', 'to' => 'X' }
      ]
    )

    assert_equal 'A', machine.state
    assert_equal true, machine.fire('plain')
    assert_equal 'B', machine.state

    # fresh machine: fire "cancelled" with a halting hook
    halted = IhelpeeFsm::Machine.new(
      'init' => 'A',
      'transitions' => [{ 'name' => 'cancelled', 'from' => 'A', 'to' => 'X' }]
    )
    halted.observe('onBeforeCancelled', ->(_ctx) { false })
    assert_equal false, halted.fire('cancelled')
    assert_equal 'A', halted.state # halt before the state change step
  end

  def test_issue_64_double_wildcard_does_not_change_state
    # covered in TestSuiteWildcards#test_double_wildcard_noop_does_not_change_state
    machine = IhelpeeFsm::Machine.new(
      'init' => 'none',
      'transitions' => [{ 'name' => 'step', 'from' => '*', 'to' => '*' }]
    )

    assert_equal 'none', machine.state
    assert machine.fire('step')
    assert_equal 'none', machine.state
    assert machine.fire('step')
    assert_equal 'none', machine.state
  end
end
