# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'set'
require_relative '../lib/ihelpee_fsm'

# Contract v2 runner: reads spec/examples/*.json and asserts the shared
# behaviour documented in contracts/README.md.

EXAMPLES_DIR = File.join(__dir__, '..', '..', 'spec', 'examples')

def load_fixtures
  fixtures = Dir[File.join(EXAMPLES_DIR, '*.json')].sort.map do |path|
    [File.basename(path, '.json'), JSON.parse(File.read(path))]
  end
  raise 'no fixtures found' if fixtures.empty?

  fixtures
end

def all_hook_ids(fixture)
  ids = []
  (fixture['expect']['lifecycle'] || []).each { |c| ids.concat(c['order']) }
  (fixture['expect']['halted'] || []).each do |c|
    ids << c['veto']
    ids.concat(c['notRun'])
  end
  ids.uniq.sort
end

class TestContract < Minitest::Test
  FIXTURES = load_fixtures

  def build(fixture)
    IhelpeeFsm::Machine.new(fixture['spec'])
  end

  def setup_machine(fixture, events)
    machine = build(fixture)
    events.each do |event|
      assert machine.fire(event), "setup event #{event} failed"
    end
    machine
  end

  FIXTURES.each do |name, fixture|
    expect = fixture['expect']

    define_method("test_#{name}_initial_state") do
      assert_equal expect['initialState'], build(fixture).state
    end

    if expect['data']
      define_method("test_#{name}_data") do
        machine = build(fixture)
        expect['data'].each do |key, value|
          assert_equal value, machine.data[key], "#{name}: data[#{key}]"
        end
      end
    end

    expect['cases'].each_with_index do |case_, i|
      define_method("test_#{name}_case_#{i}") do
        machine = setup_machine(fixture, case_['setup'])
        assert machine.can?(case_['event']), "can(#{case_['event']}) is false"
        assert machine.fire(case_['event'])
        assert_equal case_['to'], machine.state
      end
    end

    expect['invalid'].each_with_index do |case_, i|
      define_method("test_#{name}_invalid_#{i}") do
        machine = setup_machine(fixture, case_['setup'])
        assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire(case_['event']) }
        assert_equal case_['state'], machine.state
        if case_['event'] == 'nonexistent'
          assert machine.cannot?(case_['event'])
        end
      end
    end

    lifecycle = expect['lifecycle'] || []
    halted = expect['halted'] || []
    if !lifecycle.empty? || !halted.empty?
      ids = all_hook_ids(fixture)

      lifecycle.each_with_index do |case_, i|
        define_method("test_#{name}_lifecycle_#{i}") do
          machine = build(fixture)
          fired = []
          ids.each do |hook_id|
            machine.observe(hook_id, ->(_ctx) { fired << hook_id })
          end
          case_['setup'].each { |event| assert machine.fire(event) }
          fired.clear
          assert machine.fire(case_['event'])
          assert_equal case_['order'], fired, "#{name} lifecycle #{i}: hook order"
        end
      end

      halted.each_with_index do |case_, i|
        define_method("test_#{name}_halted_#{i}") do
          machine = build(fixture)
          fired = []
          veto = case_['veto']
          ids.each do |hook_id|
            machine.observe(hook_id, lambda { |_ctx|
              fired << hook_id
              false if hook_id == veto
            })
          end
          case_['setup'].each { |event| assert machine.fire(event) }
          fired.clear
          assert_equal false, machine.fire(case_['event']), "#{name} halted #{i}: fire returned true"
          assert_equal case_['state'], machine.state
          case_['notRun'].each do |hook_id|
            refute_includes fired, hook_id, "#{name} halted #{i}: #{hook_id} ran despite veto"
          end
        end
      end
    end

    # github issue #17: exceptions raised inside lifecycle hooks propagate
    # to the caller (not swallowed). Before the state-change step the state
    # is unchanged; after it, the state has already changed.
    (expect['exceptions'] || []).each_with_index do |case_, i|
      define_method("test_#{name}_exception_#{i}") do
        machine = build(fixture)
        machine.observe(case_['hook'], ->(_ctx) { raise 'boom' })
        case_['setup'].each { |event| assert machine.fire(event) }
        assert_raises(RuntimeError) { machine.fire(case_['event']) }
        assert_equal case_['state'], machine.state, "#{name} exception #{i}: state"
      end
    end

    # Introspection surface (contract v2). Each case builds the machine, runs
    # the setup events, then asserts can?/is/transitions/all_states/
    # all_transitions.
    #
    # Ordering + content parity note (decided here, documented): the TS core
    # returns transitions/all_states/all_transitions in DECLARATION order and
    # includes the 'none' pseudo-state plus the implicit 'init' transition.
    # These ports sort + dedup (see test_transitions_sorted below) and, per
    # the documented parity decisions (#20/#29 — shared with the Python port),
    # never report 'none' or the implicit 'init'. So we compare the lists as
    # SETS (order-insensitive; the ports are sorted, the core is not) and drop
    # those two implicit items from the expected side before comparing
    # all_states/all_transitions.
    (expect['introspection'] || []).each_with_index do |case_, i|
      define_method("test_#{name}_introspection_#{i}") do
        machine = setup_machine(fixture, case_['setup'])

        # can?: exact bool per event; unknown events never raise (false).
        case_['can'].each do |event, expected|
          assert_equal expected, machine.can?(event), "#{name} introspection #{i}: can?(#{event})"
        end

        # is: a target prefixed with 'list-' is a membership check over the
        # states after the prefix (internal separator '-'); a plain target is
        # an equality check. is(target) accepts both String and Array.
        case_['is'].each do |target, expected|
          result = if target.start_with?('list-')
                     machine.is(target['list-'.length..].split('-'))
                   else
                     machine.is(target)
                   end
          assert_equal expected, result, "#{name} introspection #{i}: is(#{target})"
        end

        assert_equal case_['transitions'].to_set, machine.transitions.to_set,
                     "#{name} introspection #{i}: transitions"
        expected_states = case_['allStates'].reject { |s| s == 'none' }
        assert_equal expected_states.to_set, machine.all_states.to_set,
                     "#{name} introspection #{i}: all_states"
        expected_trans = case_['allTransitions'].reject { |t| t == 'init' }
        assert_equal expected_trans.to_set, machine.all_transitions.to_set,
                     "#{name} introspection #{i}: all_transitions"
      end
    end

    # github issue #19: two machines built from the same spec are independent
    # — firing an event on one must not change the other's state.
    if expect['independentInstances']
      define_method("test_#{name}_independent_instances") do
        first = build(fixture)
        second = build(fixture)
        state_before = second.state
        transition = fixture['spec']['transitions'].find do |t|
          first.can?(t['name'])
        end
        refute_nil transition, "#{name}: no fireable event found for independence check"
        first.fire(transition['name'])
        assert_equal state_before, second.state,
                     "#{name}: instances are not independent (issue #19)"
      end
    end
  end

  def test_transitions_sorted
    machine = IhelpeeFsm::Machine.new(
      'init' => 'a',
      'transitions' => [
        { 'name' => 'zeta', 'from' => 'a', 'to' => 'b' },
        { 'name' => 'alpha', 'from' => 'a', 'to' => 'c' },
        { 'name' => 'mid', 'from' => '*', 'to' => 'a' }
      ]
    )
    assert_equal %w[alpha mid zeta], machine.transitions
  end

  def test_invalid_spec
    assert_raises(ArgumentError) { IhelpeeFsm::Machine.new('init' => '', 'transitions' => []) }
    assert_raises(ArgumentError) do
      IhelpeeFsm::Machine.new(
        'init' => 'a',
        'transitions' => [{ 'name' => 'x', 'from' => 'a', 'to' => '' }]
      )
    end
  end
end