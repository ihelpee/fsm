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
      # D2 (corrigida): each instance owns its data. The TypeScript core
      # mixes `data` into the instance key-by-key (util/mixin.ts), so muting
      # one machine never leaks into another built from the same options
      # hash. A shallow dup gives the same isolation: the mixin is shallow,
      # so nested values are still shared by reference on BOTH engines
      # (probe: f1.value = 99 leaves f2.value === 1 and opts.data.value === 1).
      data = spec['data'] || {}
      @data = data.is_a?(Hash) ? data.dup : data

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

    # Camelizes a label exactly like the TypeScript core (ts/src/util/
    # camelize.ts): splits on `_-`, lowercases the first word, capitalizes
    # the remaining words. A single word whose first character is already
    # lowercase is returned untouched. Split keeps empty fields (limit -1)
    # so "x--y" camelizes like the JS `split(/[_-]/)` (words ["x","","y"]).
    def camelize(label)
      return label if label.empty?

      words = label.split(/[_-]/, -1)
      return label if words.length == 1 && words[0][0].downcase == words[0][0]

      result = words[0].downcase
      words[1..].each do |word|
        result += word[0].to_s.upcase + word[1..].to_s.downcase
      end
      result
    end

    # Hook-id builder, exactly like camelize.prepended (ts/src/util/
    # camelize.ts): camelize the label, then capitalize its first
    # character and append to the prefix.
    # camelize_prepend('onBefore', 'GO') # => 'onBeforeGo'
    def camelize_prepend(prefix, label)
      camelized = camelize(label)
      prefix + camelized[0].upcase + camelized[1..]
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
          events.each { |e| (@hooks[camelize_prepend('onBefore', e)] ||= []) << noop }
        when 'onLeaveState'
          (@hooks['onLeaveState'] ||= []) << noop
        when 'onLeave'
          states_of.call(targets).each { |s| (@hooks[camelize_prepend('onLeave', s)] ||= []) << noop }
        when 'onTransition'
          (@hooks['onTransition'] ||= []) << noop
        when 'onEnterState'
          (@hooks['onEnterState'] ||= []) << noop
        when 'onEnter'
          states_of.call(targets).each { |s| (@hooks[camelize_prepend('onEnter', s)] ||= []) << noop }
        when 'onState'
          states_of.call(targets).each { |s| (@hooks[camelize_prepend('on', s)] ||= []) << noop }
        when 'onAfterTransition'
          (@hooks['onAfterTransition'] ||= []) << noop
        when 'onAfter'
          events.each { |e| (@hooks[camelize_prepend('onAfter', e)] ||= []) << noop }
        when 'on'
          events.each { |e| (@hooks[camelize_prepend('on', e)] ||= []) << noop }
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
        [camelize_prepend('onBefore', event), false],
        ['onLeaveState', true],
        [camelize_prepend('onLeave', from), true],
        ['onTransition', false],
        [nil, false], # doTransit
        ['onEnterState', true],
        [camelize_prepend('onEnter', to), true],
        [camelize_prepend('on', to), true],
        ['onAfterTransition', false],
        [camelize_prepend('onAfter', event), false],
        [camelize_prepend('on', event), false],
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
