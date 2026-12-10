# frozen_string_literal: true
require "json"
require "digest"
require "time"
require_relative "opencode_harness"

# Preserve an already-completed observation after a passive SSE collector timeout.
# No synthetic events, process success, timestamps, or retry intervals are written.
# Only a complete native persisted accounting log, independently matched to the
# native session and one SDK stream invocation per successful request, qualifies.
module OpenCodeGenerationRecovery
  FILENAME = "opencode-recovery.txt"
  METADATA = (%w[output.txt timing.txt instruction.txt process-status.txt] + OpenCodeHarness::EVIDENCE_FILES).freeze
  module_function

  def read(directory, session:, steps:, events:, native_process:)
    path = File.join(directory, FILENAME)
    return nil unless File.file?(path)
    record = JSON.parse(File.read(path))
    invalid = OpenCodeHarness::Invalid
    raise invalid, "Unsupported OpenCode recovery" unless record["schema_version"] == 1 &&
      record["reason"] == "event_collector_read_timeout" && record["decision"] == "retain_completed_native_observation" &&
      record["run_id"] == File.basename(directory) && record["opencode_version"] == OpenCodeHarness::VERSION &&
      record["binary_sha256"] == OpenCodeHarness::BINARY_SHA256
    hashes = record.fetch("metadata_sha256")
    raise invalid, "Recovery metadata scope differs" unless hashes.keys.sort == METADATA.sort
    hashes.each do |name, digest|
      raise invalid, "Recovered observation changed: #{name}" unless Digest::SHA256.file(File.join(directory, name)).hexdigest == digest
    end
    %w[native_database_sha256 native_log_sha256].each do |key|
      raise invalid, "Missing native recovery provenance" unless record.fetch(key).match?(/\A[0-9a-f]{64}\z/)
    end
    raise invalid, "Not a completed native invocation" unless native_process["exit_status"] == 0 && native_process["term_signal"].nil?
    raise invalid, "Wrong collector failure" unless File.read(File.join(directory, "output.txt")).include?("Net::ReadTimeout: Net::ReadTimeout")
    sid = session.fetch("info").fetch("id")
    raise invalid, "Recovery session differs" unless record["session_id"] == sid
    rows = record.fetch("native_accounting_events")
    raise invalid, "Duplicate persisted accounting events" unless rows.map { |row| row.fetch("id") }.uniq.size == rows.size
    recovered = rows.to_h do |row|
      raise invalid, "Unexpected persisted accounting event" unless row["type"] == "message.part.updated.1"
      data = row.fetch("data")
      part = data.fetch("part")
      raise invalid, "Persisted accounting identity differs" unless data["sessionID"] == sid && part["sessionID"] == sid && part["type"] == "step-finish"
      [part.fetch("id"), part]
    end
    raise invalid, "Persisted event/session accounting differs" unless rows.size == steps.size && recovered == steps
    messages = session.fetch("messages").select { |message| message.dig("info", "role") == "assistant" }
    streams = record.fetch("native_stream_log_lines")
    raise invalid, "Incomplete native log or hidden retry" unless record["native_log_error_count"] == 0 && streams.size == messages.size && messages.size == steps.size
    messages.zip(streams).each do |message, line|
      header = message.fetch("info")
      fields = line.scan(/([\w.]+)=(?:"([^"]*)"|(\S+))/).to_h { |key, quoted, plain| [key, quoted || plain] }
      stamp = (Time.iso8601(fields.fetch("timestamp")).to_f * 1000).round
      raise invalid, "Native stream identity differs" unless fields.values_at("level", "message", "providerID", "modelID", "session.id", "agent") ==
        ["INFO", "stream", header.fetch("providerID"), header.fetch("modelID"), sid, header.fetch("agent")]
      raise invalid, "Native stream is outside its completed request" unless stamp.between?(header.fetch("time").fetch("created"), header.fetch("time").fetch("completed")) && !header["error"]
      parts = message.fetch("parts").select { |part| part["type"] == "step-finish" }
      raise invalid, "Native request counters disagree" unless parts.size == 1 && parts.first.fetch("tokens") == header.fetch("tokens")
    end
    statuses = events.select { |row| row.dig("event", "type") == "session.status" }
    raise invalid, "Recovery cannot infer a retry interval" unless !statuses.empty? && statuses.all? do |row|
      row.dig("event", "properties", "sessionID") == sid && row.dig("event", "properties", "status", "type") == "busy"
    end
    raise invalid, "Native session did not finish" unless messages.last.dig("info", "finish") == "stop"
    { "steps" => recovered, "sha256" => Digest::SHA256.file(path).hexdigest,
      "reason" => record.fetch("reason"), "request_count" => messages.size }
  rescue KeyError, JSON::ParserError, ArgumentError, TypeError => e
    raise OpenCodeHarness::Invalid, e.message
  end
end
