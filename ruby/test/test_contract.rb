# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require_relative '../lib/ihelpee_fsm'

# Contract v1 runner: reads spec/examples/*.json and asserts the shared
# behaviour documented in contracts/README.md.

EXAMPLES_DIR = File.join(__dir__, '..', '..', 'spec', 'examples')

def load_fixtures
  fixtures = Dir[File.join(EXAMPLES_DIR, '*.json')].sort.map do |path|
    [File.basename(path, '.json'), JSON.parse(File.read(path))]
  end
  raise 'no fixtures found' if fixtures.empty?

  fixtures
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
    define_method("test_#{name}_initial_state") do
      assert_equal fixture['expect']['initialState'], build(fixture).state
    end

    fixture['expect']['cases'].each_with_index do |case_, i|
      define_method("test_#{name}_case_#{i}") do
        machine = setup_machine(fixture, case_['setup'])
        assert machine.can?(case_['event']), "can(#{case_['event']}) is false"
        assert machine.fire(case_['event'])
        assert_equal case_['to'], machine.state
      end
    end

    fixture['expect']['invalid'].each_with_index do |case_, i|
      define_method("test_#{name}_invalid_#{i}") do
        machine = setup_machine(fixture, case_['setup'])
        assert_raises(IhelpeeFsm::InvalidTransition) { machine.fire(case_['event']) }
        assert_equal case_['state'], machine.state
        if case_['event'] == 'nonexistent'
          assert machine.cannot?(case_['event'])
        end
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