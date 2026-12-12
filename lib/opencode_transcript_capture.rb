# frozen_string_literal: true
require "digest"
require "fileutils"
require "json"
require "tempfile"

# The model can unlink the ordinary workspace log. Keep a second, verbatim
# stream outside its mount namespace, while preserving the original live log.
class OpenCodeTranscriptCapture
  FILENAME = "opencode-transcript.txt"

  def initialize(directory:, workspace:, live_output:)
    @directory, @workspace, @live_output = directory, workspace, live_output
    raise "Capture directory is inside the workspace" if File.realpath(directory).start_with?(File.realpath(workspace) + "/") || File.realpath(directory) == File.realpath(workspace)
    @path = File.join(directory, "opencode-cli.txt")
  end

  def run
    File.open(@path, File::WRONLY | File::CREAT | File::EXCL, 0600) do |log|
      reader, writer = IO.pipe
      copying = Thread.new do
        loop do
          chunk = reader.readpartial(64 * 1024)
          log.write(chunk)
          log.flush
          @live_output.write(chunk)
          @live_output.flush
        end
      rescue EOFError
        nil
      end
      copying.report_on_exception = false
      begin
        result = yield writer
        writer.close
        copying.value
        @complete = true
        result
      ensure
        writer.close unless writer.closed?
        copying.kill if copying.alive?
        copying.join
        reader.close unless reader.closed?
      end
    end
  end

  # Called only after the agent/server stops. Never follow a model-created
  # symlink when restoring a log or publishing its bookkeeping.
  def publish
    return unless @complete
    target = File.join(@workspace, "output.txt")
    sha = Digest::SHA256.file(@path).hexdigest
    stat = File.lstat(target) rescue nil
    prior = if stat&.symlink?
      { "kind" => "symlink", "target" => File.readlink(target) }
    elsif stat&.file?
      { "kind" => "file", "sha256" => Digest::SHA256.file(target).hexdigest, "bytes" => stat.size }
    elsif stat
      raise "Unexpected workspace transcript file type"
    else
      { "kind" => "missing" }
    end
    matched = prior["kind"] == "file" && prior["sha256"] == sha
    if !matched && prior["kind"] == "file"
      collision = File.join(@directory, "workspace-output-before-restore.txt")
      raise "Transcript collision evidence already exists" if File.exist?(collision)
      FileUtils.cp(target, collision)
      File.chmod(0600, collision)
    end
    replace(target) { |file| File.open(@path, "rb") { |source| IO.copy_stream(source, file) } } unless matched
    record = { "schema_version" => 1, "format" => "opencode-protected-native-cli-tee-v1",
      "run_id" => File.basename(@workspace), "sha256" => sha, "bytes" => File.size(@path),
      "workspace_log" => prior, "restored" => !matched }
    replace(File.join(@workspace, FILENAME)) { |file| file.write(JSON.pretty_generate(record) + "\n") }
    @published = true
  end

  def discard
    File.unlink(@path) if @published && File.file?(@path)
  end

  def self.read(directory)
    path = File.join(directory, FILENAME)
    return nil unless File.file?(path)
    record = JSON.parse(File.read(path))
    output = File.join(directory, "output.txt")
    raise ArgumentError, "Invalid protected transcript receipt" unless record["schema_version"] == 1 &&
      record["format"] == "opencode-protected-native-cli-tee-v1" && record["run_id"] == File.basename(directory) &&
      record["bytes"] == File.size(output) && record["sha256"] == Digest::SHA256.file(output).hexdigest &&
      [true, false].include?(record["restored"]) && %w[file missing symlink].include?(record.dig("workspace_log", "kind"))
    record
  end

  private

  def replace(target)
    Tempfile.create([".opencode-capture-", ".tmp"], @workspace) do |file|
      file.binmode
      yield file
      file.flush
      # Tempfile defaults to 0600. Published evidence must be readable by the
      # separate campaign-controller account, just like other native metadata.
      # Only the protected capture/collision copies remain private (0600).
      file.chmod(0644)
      File.rename(file.path, target)
    end
  end
end
