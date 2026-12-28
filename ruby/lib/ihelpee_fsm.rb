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
  # tests (contracts/). Contract v2 is documented in contracts/README.md.
  class Machine
    attr_reader :state, :data

    def initialize(spec)
      @states = {}
      @map = {}      # state => { event => destination }
      @wildcard = {} # event => destination
      @hooks = {}    # hook id => [hooks]
      @data = spec['data'] || {}

      # init is required (parity decision shared with the Python port: the
      # TS core's implicit 'none' pseudo-state default is not ported; tests
      # declare 'none' explicitly when they need it).
      init = spec['init']
      raise ArgumentError, 'fsm: init state is required' if init.nil?

      if init.is_a?(Hash)
        # custom init transition object ({ 'name', 'from', 'to' }), like the
        # TypeScript core: the construction fires the named init transition.
        init_name = init['name']
        init_to   = init['to']
        raise ArgumentError, 'fsm: init transition requires name and to' if init_name.nil? || init_name.empty? || init_to.nil? || init_to.to_s.empty?
        init_from = init['from'] || 'none'
        @init_name = init_name
        add_state(init_from)
        add_state(init_to)
        (@map[init_from] ||= {})[init_name] = init_to
        @state      = init_from
        @init_dest  = init_to
      else
        raise ArgumentError, 'fsm: init state is required' if init.empty?
        @init_name = 'init'
        @state     = init
        @init_dest = init # implicit init transition is a no-op (from == to)
        add_state(init)
      end

      (spec['transitions'] || []).each do |transition|
        name = transition['name']
        to = transition['to']
        # parity note: the TS core treats an empty string as missing (falsy),
        # but the Ruby contract suite (test_contract.rb) requires an explicit
        # error for `to: ''`; a missing `to` is the wildcard (no-op).
        raise ArgumentError, "fsm: transition #{name}: to state is required" if to.is_a?(String) && to.empty?

        # `to: '*'` (or a missing `to`) is the wildcard destination: the
        # transition is a no-op that keeps the current state (parity with
        # the TypeScript core).
        to = WILDCARD if to.nil?

        from_spec = transition.fetch('from', WILDCARD)
        froms = from_spec.is_a?(Array) ? from_spec : [from_spec]
        raise ArgumentError, "fsm: transition #{name}: from list is empty" if froms.empty?

        froms.each do |from_state|
          add_state(from_state)
          # destination states are declared by the transition itself, even
          # when they never appear as a `from` (parity with the TS core's
          # mapTransition, which adds the `to` state)
          add_state(to) if to != WILDCARD
          if from_state == WILDCARD
            @wildcard[name] = to
          else
            (@map[from_state] ||= {})[name] = to
          end
        end
      end

      register_callbacks(spec['callbacks'] || {})

      # implicit init transition: fires the hooks registered for the init
      # event (contract v2). For a custom init object this moves the state.
      run_lifecycle(@init_name, @state, @init_dest)
    end

    def can?(event)
      @map.fetch(@state, {}).key?(event) || @wildcard.key?(event)
    end

    def cannot?(event)
      !can?(event)
    end

    # true when the current state equals target; a list of states matches
    # when the current state is included in it (parity with the TS core).
    def is(target)
      target.is_a?(Array) ? target.include?(@state) : @state == target
    end

    # Runs the event. Raises InvalidTransition when unavailable;
    # returns false when a hook halted the transition.
    def fire(event)
      to = resolve_destination(event)
      raise InvalidTransition.new(event, @state) if to.nil?

      from = @state
      return false if run_lifecycle(event, from, to)

      true
    end

    # Registers an extra hook for a hook id (used by contract runners to log
    # hook firing order). Hook ids are camelized: "onBeforeOpen".
    def observe(hook_id, hook)
      (@hooks[hook_id] ||= []) << hook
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

    # Resolves fire's destination: state-specific first, then wildcard.
    # Returns the current state for wildcard ('*') destinations (no-op
    # transitions keep the state, parity with the TypeScript core) and nil
    # when the event is unavailable.
    def resolve_destination(event)
      mapped = @map.fetch(@state, {})[event]
      mapped ||= @wildcard[event] if mapped.nil?
      return nil if mapped.nil?

      mapped == WILDCARD ? @state : mapped
    end

    def cap(s)
      s.empty? ? s : s[0].upcase + s[1..]
    end

    def add_state(name)
      @states[name] = true
    end

    # Translates the callbacks JSON into the fixed lifecycle queue
    # (contract v2, see contracts/README.md).
    def register_callbacks(callbacks)
      events_of = lambda do |targets|
        events = targets.values.flat_map { |v| v.is_a?(Array) ? v : [v] }
        events.uniq.sort
      end
      states_of = lambda { |targets| targets.keys.reject { |s| s == WILDCARD }.sort }
      has_wildcard = lambda { |targets| targets.key?(WILDCARD) }
      noop = ->(_ctx) { nil }

      callbacks.each do |family, targets|
        events = events_of.call(targets)
        case family
        when 'onBeforeTransition'
          @hooks['onBeforeTransition'] ||= []
          @hooks['onBeforeTransition'] << noop if has_wildcard.call(targets) || !events.empty?
        when 'onBefore'
          events.each { |e| (@hooks["onBefore#{cap(e)}"] ||= []) << noop }
        when 'onLeaveState'
          (@hooks['onLeaveState'] ||= []) << noop
        when 'onLeave'
          states_of.call(targets).each { |s| (@hooks["onLeave#{cap(s)}"] ||= []) << noop }
        when 'onTransition'
          (@hooks['onTransition'] ||= []) << noop
        when 'onEnterState'
          (@hooks['onEnterState'] ||= []) << noop
        when 'onEnter'
          states_of.call(targets).each { |s| (@hooks["onEnter#{cap(s)}"] ||= []) << noop }
        when 'onState'
          states_of.call(targets).each { |s| (@hooks["on#{cap(s)}"] ||= []) << noop }
        when 'onAfterTransition'
          (@hooks['onAfterTransition'] ||= []) << noop
        when 'onAfter'
          events.each { |e| (@hooks["onAfter#{cap(e)}"] ||= []) << noop }
        when 'on'
          events.each { |e| (@hooks["on#{cap(e)}"] ||= []) << noop }
        else
          raise ArgumentError, "fsm: unknown callbacks family #{family}"
        end
      end
    end

    # Executes the fixed hook queue (contract v2). Returns true when a hook
    # halted the transition. The state changes in the middle of the queue,
    # exactly like the TypeScript core.
    def run_lifecycle(event, from, to)
      changed = from != to
      ctx = { 'event' => event, 'from' => from, 'to' => to, 'transition' => event }

      steps = [
        ['onBeforeTransition', false],
        ["onBefore#{cap(event)}", false],
        ['onLeaveState', true],
        ["onLeave#{cap(from)}", true],
        ['onTransition', false],
        [nil, false], # doTransit
        ['onEnterState', true],
        ["onEnter#{cap(to)}", true],
        ["on#{cap(to)}", true],
        ['onAfterTransition', false],
        ["onAfter#{cap(event)}", false],
        ["on#{cap(event)}", false],
      ]

      steps.each do |id, only_when_changed|
        if id.nil?
          if changed
            add_state(to)
            @state = to
          end
          next
        end
        next if only_when_changed && !changed

        (@hooks[id] || []).each do |hook|
          return true if hook.call(ctx) == false
        end
      end
      false
    end
  end
end
