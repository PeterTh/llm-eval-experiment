# frozen_string_literal: true
require "minitest/autorun"
require "tmpdir"
require "stringio"
require "fileutils"
require_relative "../lib/opencode_transcript_capture"
require_relative "opencode_fixture"

class OpenCodeTranscriptCaptureTest < Minitest::Test
  include OpenCodeFixture

  def setup
    @root = Dir.mktmpdir("opencode-capture-test-", "/tmp")
    @workspace = File.join(@root, "observation")
    @protected = File.join(@root, "protected")
    FileUtils.mkdir_p([@workspace, @protected])
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_unlinked_workspace_log_is_restored_verbatim_after_capture
    path = File.join(@workspace, "output.txt")
    File.open(path, "wb") do |live|
      capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: live)
      status = capture.run do |stream|
        pid = Process.spawn("ruby", "-e", 'STDOUT.sync=true; puts "before"; File.unlink(ARGV[0]); STDERR.puts "after"', path,
          out: stream, err: stream)
        Process.wait2(pid).last
      end
      assert status.success?
      refute File.exist?(path)
      capture.publish
      assert_equal "before\nafter\n", File.binread(path)
      receipt = OpenCodeTranscriptCapture.read(@workspace)
      assert receipt.fetch("restored")
      assert_equal "missing", receipt.dig("workspace_log", "kind")
      capture.discard
      refute File.exist?(File.join(@protected, "opencode-cli.txt"))
    end
  end

  def test_existing_live_stream_is_not_rewritten
    path = File.join(@workspace, "output.txt")
    File.open(path, "wb") do |live|
      capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: live)
      assert_equal 124, capture.run { |stream| stream.write("partial\n"); 124 }
      inode = File.stat(path).ino
      capture.publish
      assert_equal inode, File.stat(path).ino
      refute OpenCodeTranscriptCapture.read(@workspace).fetch("restored")
    end
  end

  def test_symlink_collision_does_not_modify_its_target
    outside = File.join(@root, "unrelated.txt")
    File.write(outside, "unchanged")
    File.symlink(outside, File.join(@workspace, "output.txt"))
    capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: StringIO.new)
    capture.run { |stream| stream.write("native stream\n") }
    capture.publish
    assert_equal "unchanged", File.read(outside)
    refute File.symlink?(File.join(@workspace, "output.txt"))
    assert_equal "native stream\n", File.read(File.join(@workspace, "output.txt"))
  end

  def test_changed_log_is_preserved_before_restoring_native_stream
    File.write(File.join(@workspace, "output.txt"), "model-created replacement")
    capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: StringIO.new)
    capture.run { |stream| stream.write("native stream\n") }
    capture.publish
    assert_equal "model-created replacement", File.read(File.join(@protected, "workspace-output-before-restore.txt"))
    assert_equal "native stream\n", File.read(File.join(@workspace, "output.txt"))
  end

  def test_native_accounting_still_checks_the_protected_transcript
    opencode_fixture(@workspace)
    original = File.binread(File.join(@workspace, "output.txt"))
    capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: StringIO.new)
    capture.run { |stream| stream.write(original) }
    capture.publish
    report = OpenCodeGenerationObservation.read(@workspace, model: "openai/gpt-6.1-sol", effort: "medium")
    assert_equal "completed", report.fetch("outcome")
    assert_equal 110, report.fetch("total_tokens")
    assert_equal Digest::SHA256.hexdigest(original), report.dig("transcript_capture", "sha256")
    File.open(File.join(@workspace, "output.txt"), "a") { |f| f.write("changed") }
    assert_raises(OpenCodeGenerationObservation::Invalid) do
      OpenCodeGenerationObservation.read(@workspace, model: "openai/gpt-6.1-sol", effort: "medium")
    end
  end

  def test_duplicate_capture_refuses_to_overwrite_evidence
    capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: StringIO.new)
    capture.run { |stream| stream.write("first") }
    assert_raises(Errno::EEXIST) { capture.run { |stream| stream.write("replacement") } }
    assert_equal "first", File.read(File.join(@protected, "opencode-cli.txt"))
  end

  def test_published_evidence_is_readable_by_the_separate_controller_account
    previous_umask = File.umask(0077)
    capture = OpenCodeTranscriptCapture.new(directory: @protected, workspace: @workspace, live_output: StringIO.new)
    capture.run { |stream| stream.write("native stream\n") }
    assert_equal 0600, File.stat(File.join(@protected, "opencode-cli.txt")).mode & 0777
    capture.publish
    %w[output.txt opencode-transcript.txt].each do |name|
      assert_equal 0644, File.stat(File.join(@workspace, name)).mode & 0777
    end
    assert_equal 0600, File.stat(File.join(@protected, "opencode-cli.txt")).mode & 0777
    assert OpenCodeTranscriptCapture.read(@workspace).fetch("restored")
  ensure
    File.umask(previous_umask) if previous_umask
  end
end
