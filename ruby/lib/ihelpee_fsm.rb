# frozen_string_literal: true

module IhelpeeFsm
  # Raised until the engine is ported.
  class NotImplementedError_ < NotImplementedError; end

  # A finite state machine. Not implemented yet.
  #
  # The real engine reads the language-neutral specification in spec/ and must
  # pass the contract tests in contracts/. This is a placeholder; the real
  # engine is being ported from the TypeScript core.
  class Machine
    def initialize(spec)
      raise NotImplementedError_, 'fsm: Ruby implementation not implemented yet'
    end

    def state
      ''
    end
  end
end