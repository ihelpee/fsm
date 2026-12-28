# frozen_string_literal: true

module IhelpeeFsm
  WILDCARD = '*'

  # Raised when firing an event unavailable in the current state.
  class InvalidTransition < StandardError
    attr_reader :event, :from_state

    def initialize(event, from_state)
      @event = event
      @from_state = from_state
      super("transition is invalid in current state: #{event} from #{from_state}")
    end
  end

  # A finite state machine built from a specification hash.
  #
  # Reads the language-neutral specification (spec/) and passes the contract
  # tests (contracts/). Contract v1 is documented in contracts/README.md.
  class Machine
    attr_reader :state

    def initialize(spec)
      init = spec['init']
      raise ArgumentError, 'fsm: init state is required' if init.nil? || init.empty?

      @state = init
      @states = { init => true }
      @map = {}      # state => { event => destination }
      @wildcard = {} # event => destination

      (spec['transitions'] || []).each do |transition|
        name = transition['name']
        to = transition['to']
        raise ArgumentError, "fsm: transition #{name}: to state is required" if to.nil? || to.to_s.empty?

        from_spec = transition.fetch('from', WILDCARD)
        froms = from_spec.is_a?(Array) ? from_spec : [from_spec]
        raise ArgumentError, "fsm: transition #{name}: from list is empty" if froms.empty?

        froms.each do |from_state|
          add_state(from_state)
          if from_state == WILDCARD
            @wildcard[name] = to
          else
            (@map[from_state] ||= {})[name] = to
          end
        end
      end
    end

    def can?(event)
      return true if @map.fetch(@state, {}).key?(event)

      @wildcard.key?(event)
    end

    def cannot?(event)
      !can?(event)
    end

    # Runs the event. Raises InvalidTransition when unavailable.
    def fire(event)
      to = @map.fetch(@state, {})[event] || @wildcard[event]
      raise InvalidTransition.new(event, @state) if to.nil?

      add_state(to)
      @state = to
      true
    end

    # Events available from the current state, sorted.
    def transitions
      names = @map.fetch(@state, {}).keys | @wildcard.keys
      names.sort
    end

    # Every state known to the machine, sorted.
    def all_states
      @states.keys.sort
    end

    # Every event declared, sorted.
    def all_transitions
      names = @map.values.flat_map(&:keys) | @wildcard.keys
      names.uniq.sort
    end

    private

    def add_state(name)
      @states[name] = true
    end
  end
end