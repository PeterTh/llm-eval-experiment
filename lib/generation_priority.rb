# frozen_string_literal: true
require "json"
require "digest"

# A finished priority campaign has no future reset to wait for. Never mistake
# an absent STOP file, stale tranche receipt, or partial run for completion.
module GenerationPriority
  module_function

  def completed_receipt(root)
    manifest = JSON.parse(File.read(File.join(root, "campaign.json")))
    progress = JSON.parse(File.read(File.join(root, "progress.json")))
    completion = JSON.parse(File.read(File.join(root, "completion.json")))
    expected = manifest.fetch("expected_runs")
    identity = manifest.fetch("campaign_id")
    raise "Priority completion identity differs" unless progress["campaign_id"] == identity && completion["campaign_id"] == identity
    raise "Priority campaign is incomplete" unless progress["status"] == "complete" && progress["completed"] == expected &&
      progress["expected"] == expected && progress["active_id"].nil? && completion["observations"] == expected
    ids = File.readlines(File.join(root, "run-ids.txt"), chomp: true)
    observations = Dir[File.join(root, "observations/*.json")].map { |path| File.basename(path, ".json") }
    raise "Priority observation scope differs" unless ids.size == expected && ids.uniq.size == expected && ids.sort == observations.sort
    { "path" => root, "state" => "complete", "verified_preserved_observations" => expected,
      "state_receipt_sha256" => Digest::SHA256.file(File.join(root, "completion.json")).hexdigest,
      "resume_not_before" => nil, "constraint" => "Prior campaign is complete; no reset or automatic restart is pending." }
  end

  def verify_guard!(record)
    if record["state"] == "complete"
      raise "Priority completion changed" unless completed_receipt(record.fetch("path")) == record
    else
      raise "Priority STOP guard absent" unless File.file?(File.join(record.fetch("path"), "STOP"))
    end
  end
end
