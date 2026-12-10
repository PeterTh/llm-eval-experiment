# frozen_string_literal: true
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/generation_priority"

class GenerationPriorityTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("priority-test-", "/tmp")
    @progress = { "campaign_id" => "batch", "status" => "complete", "completed" => 1, "expected" => 1, "active_id" => nil }
    File.write(File.join(@root, "campaign.json"), JSON.generate({ "campaign_id" => "batch", "expected_runs" => 1 }))
    File.write(File.join(@root, "progress.json"), JSON.generate(@progress))
    File.write(File.join(@root, "completion.json"), JSON.generate({ "campaign_id" => "batch", "observations" => 1 }))
    File.write(File.join(@root, "run-ids.txt"), "first\n")
    FileUtils.mkdir_p(File.join(@root, "observations"))
    File.write(File.join(@root, "observations/first.json"), "{}")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_completed_campaign_needs_neither_stop_nor_future_reset
    record = GenerationPriority.completed_receipt(@root)
    assert_equal "complete", record.fetch("state")
    assert_nil record.fetch("resume_not_before")
    GenerationPriority.verify_guard!(record)
    File.write(File.join(@root, "completion.json"), "{}")
    assert_raises(RuntimeError) { GenerationPriority.verify_guard!(record) }
  end

  def test_incomplete_or_different_observation_set_is_not_completion
    @progress["completed"] = 0
    File.write(File.join(@root, "progress.json"), JSON.generate(@progress))
    assert_raises(RuntimeError) { GenerationPriority.completed_receipt(@root) }
    @progress["completed"] = 1
    File.write(File.join(@root, "progress.json"), JSON.generate(@progress))
    File.rename(File.join(@root, "observations/first.json"), File.join(@root, "observations/other.json"))
    assert_raises(RuntimeError) { GenerationPriority.completed_receipt(@root) }
  end

  def test_unfinished_campaign_still_requires_stop
    record = { "path" => @root }
    assert_raises(RuntimeError) { GenerationPriority.verify_guard!(record) }
    File.write(File.join(@root, "STOP"), "paused")
    GenerationPriority.verify_guard!(record)
  end
end
