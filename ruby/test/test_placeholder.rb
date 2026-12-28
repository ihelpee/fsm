# frozen_string_literal: true

require 'minitest/autorun'
require 'ihelpee_fsm'

class TestPlaceholder < Minitest::Test
  def test_placeholder_raises_not_implemented
    assert_raises(NotImplementedError) do
      IhelpeeFsm::Machine.new({})
    end
  end
end