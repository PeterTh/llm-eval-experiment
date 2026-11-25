# frozen_string_literal: true
require "minitest/autorun"

class TimingTemplateSetupPolicyTest < Minitest::Test
  PROMPTS = %w[
    timing_audit_prompt.txt timing_fix_prompt.txt timing_fix_review_prompt.txt
    timing_fix_adjudication_prompt.txt
  ].freeze

  def test_setup_policy_is_consistent_and_prompt_formatting_remains_valid
    blocks = PROMPTS.map do |name|
      text = File.read(File.expand_path("../tools/timing_audit/prompts/#{name}", __dir__))
      block = text[/Black-Scholes fixed-size template setup.*?requirement is unchanged\./m]
      refute_nil block, name
      assert_includes block, "independent of the requested option count"
      assert_includes block, "does not exempt option-count-dependent numerical computation"
      assert_includes block, "rank aggregation, or completed device work"
      values = text.scan(/%\{([a-z_]+)\}/).flatten.to_h { |key| [key.to_sym, "fixture"] }
      assert_includes(text % values, block)
      block
    end
    assert_equal 1, blocks.uniq.size
  end

  def test_qt_preprocessing_requirement_remains_separate
    text = File.read(File.expand_path("../tools/timing_audit/prompts/qtclustering_boundary_prompt.txt", __dir__))
    assert_includes text, "These must be timed"
    assert_includes text, "incomplete_timed_region"
    refute_includes text, "fixed-size template setup may remain outside timing"
  end
end
