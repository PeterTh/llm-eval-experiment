#!/usr/bin/env ruby
# frozen_string_literal: true
require "json"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require "time"
require "socket"
require "optparse"
require_relative "../lib/experiment_selection"
require_relative "../lib/opencode_harness"
require_relative "../lib/generation_filesystem"
require_relative "../lib/generation_priority"

# Host-specific campaign preparation. It freezes only committed method sources,
# never changes the user's worktree, never launches an inference, and preserves
# the suspended Fable campaign. Launch preflight and generation separately.
def checked(*command)
  output, error, status = Open3.capture3(*command)
  raise "#{command.first} failed: #{error}" unless status.success?
  output
end

def archive(repository, destination, revision = "HEAD")
  FileUtils.mkdir_p(destination)
  statuses = Open3.pipeline(["git", "-C", repository, "archive", revision], ["tar", "-xf", "-", "-C", destination])
  raise "Snapshot extraction failed" unless statuses.all?(&:success?)
end

def hashes(directory)
  Dir[File.join(directory, "**", "*"), File.join(directory, "**", ".*")].uniq.sort.select { |path| File.file?(path) }.to_h do |path|
    [path.delete_prefix(directory + "/"), Digest::SHA256.file(path).hexdigest]
  end
end

profile_name = "gpt-6.1-sol-oc-medium"
go_balance_disabled = false
runtime_parent = "/tmp"
OptionParser.new do |options|
  options.banner = "Usage: prepare_opencode_campaign.rb [--profile=PROFILE]"
  options.on("--profile=PROFILE", "Approved OpenCode campaign profile") { |value| profile_name = value }
  options.on("--go-balance-fallback-disabled", "Operator confirmed Go Use balance is off") { go_balance_disabled = true }
  options.on("--runtime-parent=PATH", "Existing local scratch directory for the frozen executable/runtime") { |value| runtime_parent = File.realpath(value) }
end.parse!
raise "Unexpected arguments: #{ARGV.join(' ')}" unless ARGV.empty?
profile = OpenCodeHarness.live_profile(profile_name)
go_access = profile["access"] == "opencode-go"
raise "Confirm that Go Use balance is off before preparing this campaign" if go_access && !go_balance_disabled
repo = File.expand_path("..", __dir__)
bench_repo = File.expand_path("../benchmarks", repo)
source_repo = File.join(Dir.home, "llm_para_experiments")
raise "Benchmark worktree not clean" unless checked("git", "-C", bench_repo, "status", "--porcelain").empty?
sequential_commit = "2bc11aeac658a87b5cae25d03e0669f65d32922e"
checked("git", "-C", bench_repo, "cat-file", "-e", "#{sequential_commit}^{commit}")
raise "Staged source changes" unless checked("git", "-C", source_repo, "diff", "--cached", "--name-only").empty?
pids, status = Open3.capture2("pgrep", "-u", "llmtest")
raise "Evaluation account is busy: #{pids}" unless status.exitstatus == 1 && pids.empty?
binary = "/home/llmtest/.local/share/opencode-eval/versions/#{OpenCodeHarness::VERSION}/opencode"
raise "Installed executable changed" unless Digest::SHA256.file(binary).hexdigest == OpenCodeHarness::BINARY_SHA256
fable = File.join(Dir.home, "llm_para_campaigns/20261011-092100-fable51-medium")
progress_path = File.join(fable, "progress.json")
if File.file?(progress_path) && JSON.parse(File.read(progress_path))["status"] == "complete"
  priority_record = GenerationPriority.completed_receipt(fable)
else
  pause_path = File.join(fable, "operator-pause-20261017.json")
  pause = JSON.parse(File.read(pause_path))
  raise "Fable is not fully paused" unless File.exist?(File.join(fable, "STOP")) && pause["state"] == "operator_paused" && pause["automatic_restart_enabled"] == false
  preserved = pause.fetch("observation_sha256")
  raise "Fable preserved scope differs" unless preserved.size == 95
  preserved.each do |name, digest|
    raise "Paused Fable observation changed: #{name}" unless Digest::SHA256.file(File.join(fable, "observations", name)).hexdigest == digest
  end
  pause_count = preserved.size
  pause_reset = pause.fetch("next_weekly_reset")
  tranche_files = [
    ["quota-resume-20261030/tranche-completion-20261031.json", "retained-after-tranche-20261031-sha256.json"],
    ["filesystem-isolation-20261024/tranche-completion.json", "retained-after-tranche-sha256.json"]
  ]
  latest = tranche_files.find { |receipt, _| File.file?(File.join(fable, receipt)) }
  if latest
    tranche_path = File.join(fable, latest.first)
    tranche = JSON.parse(File.read(tranche_path))
    raise "Fable tranche is not suspended" unless tranche["status"] == "quota_paused_account_idle" && tranche["automatic_restart_enabled"] == false
    retained_path = File.join(File.dirname(tranche_path), latest.last)
    raise "Fable retention manifest changed" unless Digest::SHA256.file(retained_path).hexdigest == tranche.fetch("retained_files_sha256")
    retained = JSON.parse(File.read(retained_path))
    pause_count = tranche.fetch("completed")
    raise "Fable retained scope differs" unless retained.keys.map { |name| name.split("/").first }.uniq.size == pause_count
    retained.each do |name, digest|
      raise "Paused Fable source changed: #{name}" unless Digest::SHA256.file(File.join(source_repo, "20261011-092100", name)).hexdigest == digest
    end
    progress = JSON.parse(File.read(File.join(fable, "progress.json")))
    raise "Fable progress differs" unless progress.fetch("completed") == pause_count && Dir[File.join(fable, "observations/*.json")].size == pause_count
    tranche.fetch("observation_sha256", {}).each do |name, digest|
      raise "Paused Fable observation changed: #{name}" unless Digest::SHA256.file(File.join(fable, "observations", name)).hexdigest == digest
    end
    reset = if tranche["next_weekly_reset"]
      Time.iso8601(tranche.fetch("next_weekly_reset"))
    else
      tranche.fetch("quota").fetch("limits").select { |limit| limit["kind"] == "weekly_scoped" && limit["is_active"] }.map { |limit| Time.iso8601(limit.fetch("resets_at")) }.max
    end
    raise "Missing Fable weekly reset" unless reset
    pause_reset = reset.utc.iso8601
    pause_path = tranche_path
  end
  priority_record = { "path" => fable, "pause_receipt_sha256" => Digest::SHA256.file(pause_path).hexdigest,
    "resume_not_before" => pause_reset, "verified_preserved_observations" => pause_count,
    "constraint" => "Fable remains fully suspended; campaigns never run concurrently under llmtest." }
end
fable_manifest = JSON.parse(File.read(File.join(fable, "campaign.json")))
%w[generation_unit monitor_unit monitor_timer].each do |key|
  raise "Fable service is active" unless checked("systemctl", "--user", "show", fable_manifest.fetch(key), "-p", "ActiveState", "--value").strip == "inactive"
end
benchmarks = %w[black-scholes cahn-hilliard cholesky floydwarshall matmul nbody qtclustering roomsim spmv stencil3d unstructured]
backends = %w[omp cuda mpi hybrid]
profiles = { profile_name => profile.slice("model", "reasoning_effort") }
ids = ExperimentSelection.configurations(benchmarks: benchmarks, models: profiles.keys, backends: backends, repetitions: 5).map { |configuration| ExperimentSelection.id(configuration) }
preflights = %w[black-scholes_omp nbody_cuda floydwarshall_mpi qtclustering_hybrid].map do |pair|
  benchmark, backend = pair.split("_")
  "#{benchmark}_#{profiles.keys.first}_#{backend}_r1"
end
batch = Time.now.utc.strftime("%Y%m%d-%H%M%S")
campaign = File.join(Dir.home, "llm_para_campaigns/#{batch}-#{profile.fetch('slug')}")
results = File.join(source_repo, batch)
raise "Campaign already exists" if File.exist?(campaign) || File.exist?(results) || File.exist?("/home/llmtest/evals/#{batch}")
raise "Runtime scratch must not be on NFS" if checked("findmnt", "-n", "-o", "FSTYPE", "-T", runtime_parent).strip.start_with?("nfs")
runtime = Dir.mktmpdir("#{profile.fetch('slug')}-generation-", runtime_parent)
FileUtils.chmod(0755, runtime)
FileUtils.mkdir_p(campaign, mode: 0700)
FileUtils.mkdir_p(results)
# Interrupted private runtime state can include OAuth material; the generic
# residue archive must not make it readable by later evaluation invocations.
FileUtils.mkdir_p(File.join(Dir.home, "llm_para_agent_residue", batch), mode: 0700)
archive(repo, File.join(campaign, "method"))
FileUtils.cp_r(File.join(campaign, "method"), File.join(runtime, "experiment"))
archive(bench_repo, File.join(runtime, "benchmarks"), sequential_commit)
FileUtils.cp_r(File.join(runtime, "benchmarks"), File.join(campaign, "sequential-input"))
FileUtils.cp(binary, File.join(runtime, "opencode"), preserve: true)
%w[run_opencode_campaign.rb monitor_generation_campaign.rb].each do |name|
  destination = name == "run_opencode_campaign.rb" ? "run.rb" : "monitor.rb"
  FileUtils.cp(File.join(campaign, "method/tools", name), File.join(runtime, destination))
  FileUtils.cp(File.join(runtime, destination), File.join(campaign, destination))
end
[runtime, campaign].each { |path| File.write(File.join(path, "campaign.path"), campaign + "\n") }
File.write(File.join(campaign, "run-ids.txt"), ids.join("\n") + "\n")
File.write(File.join(campaign, "preflight-ids.txt"), preflights.join("\n") + "\n")
manifest = { "schema_version" => 1, "campaign_id" => batch, "prepared_at" => Time.now.utc.iso8601,
  "phase" => "production_preflight", "host" => Socket.gethostname, "label" => profile.fetch("label"),
  "source_repository" => "https://github.com/PeterTh/llm-eval-experiment", "source_commit" => checked("git", "-C", repo, "rev-parse", "HEAD").strip,
  "source_note" => "Committed method snapshot only; unrelated worktree edits are not selected or copied.",
  "files" => hashes(File.join(runtime, "experiment")), "benchmark_files" => hashes(File.join(runtime, "benchmarks")),
  "sequential_source_repository" => "https://github.com/PeterTh/llm-eval-benchmarks", "sequential_source_commit" => sequential_commit,
  "harness" => "opencode", "opencode_version" => OpenCodeHarness::VERSION,
  "opencode_tag_commit" => "e3c4eb242585dcd77be1a867391b7c25fd47ce52", "opencode_binary" => File.join(runtime, "opencode"),
  "opencode_binary_sha256" => OpenCodeHarness::BINARY_SHA256,
  "opencode_release_archive_sha256" => "13a8fb2978302071b86f9d7e00da9c8895f9cd846978379c3bdc6a5333536c9b",
  "opencode_auth_file" => go_access ? "/home/llmtest/.local/share/opencode-eval/go-access/data/opencode/auth.json" : "/home/llmtest/.local/share/opencode-eval/access/data/opencode/auth.json",
  "opencode_access" => go_access ? "opencode-go" : "openai-oauth",
  "authentication" => go_access ? "Operator-subscribed OpenCode Go Plus; dedicated API key; Use balance confirmed off; no other provider enabled" : "OpenCode built-in ChatGPT Pro/Plus OAuth; no API-key, credit or fallback provider enabled by this campaign",
  "go_balance_fallback_disabled" => go_access ? go_balance_disabled : nil,
  "go_free_only" => go_access ? profile.fetch("free_only") : nil,
  "opencode_output_token_policy" => OpenCodeHarness.output_token_policy(profile.fetch("model")),
  "generation_filesystem_policy" => GenerationFilesystem::POLICY,
  "models" => profiles, "benchmarks" => benchmarks, "backends" => backends, "repetitions" => 5,
  "expected_runs" => ids.size, "per_run_timeout_seconds" => 14400, "preflight_ids" => preflights,
  "workspace" => "/home/llmtest/evals/#{batch}", "persistent_results" => results, "runtime_root" => runtime,
  "working_directory" => File.join(runtime, "experiment"), "source_branch" => checked("git", "-C", source_repo, "branch", "--show-current").strip,
  "initial_generated_source_commit" => checked("git", "-C", source_repo, "rev-parse", "HEAD").strip,
  "preflight_unit" => "llm-#{profile.fetch('unit_slug')}-preflight-#{batch}.service", "generation_unit" => "llm-#{profile.fetch('unit_slug')}-generation-#{batch}.service",
  "monitor_unit" => "llm-#{profile.fetch('unit_slug')}-monitor-#{batch}.service", "monitor_timer" => "llm-#{profile.fetch('unit_slug')}-monitor-#{batch}.timer",
  "paused_campaign" => priority_record,
  "comparison" => { "native_batch" => profile["native_batch"], "native_profile" => profile["native_profile"],
    "native_sol_batch" => "20261006-204623", "native_sol_profile" => "gpt-6.1-sol-medium",
    "native_sonnet_batch" => "20261014-212207", "native_sonnet_profile" => "claude-sonnet-5.5-cc-medium",
    "deferred_profile" => "claude-sonnet-5.5-oc-medium",
    "deferral_reason" => "Anthropic authentication/billing setup deferred by the operator; no API billing, credit fallback, identity spoofing or Claude Code loop substitution enabled.",
    "interpretation" => "Historical native baselines with the same sequential input and budget; model aliases are not immutable snapshots. Stock OpenCode model-specific prompts/adapters are retained; not a pure model-only causal comparison." },
  "retention" => "Local NVMe runtime and workspaces; persistent source, transcripts and compact metadata under home. No binaries, dependency trees, raw session databases or credentials in Git.",
  "reuse" => "All four predeclared production preflights count toward 220 observations regardless of generated-program correctness.",
  "monitoring" => "Serial admission/cleanup checks between observations, approximately four-hour monitoring after preflight.",
  "accounting" => "Exact native per-request step-finish usage includes compaction; input includes cache, output includes reasoning. Observed scheduled retry waits are excluded from elapsed time; API-only time is unavailable.",
  "next_stages" => ["Commit original generated sources", "Established validation", "Luna/high static timing review of successful MPI/hybrid and all-backend QT; Sol 6.1 adjudication only when uncertain", "Single timing-only correction commit and affected validation", "Established-size scoped benchmarking with hourly checks", "New winner reviews, pricing, package and website integration"] }
if go_access
  manifest["go_catalog_contract"] = profile.fetch("catalog_contract") if profile["catalog_contract"]
  manifest["comparison"] = {
    "scope" => profile["native_batch"] ? "Same named model and effort in native Claude Code versus OpenCode via Go; provider route also changes." : "Additional model in the established OpenCode harness; not a native-harness comparison for this exact model.",
    "native_batch" => profile["native_batch"], "native_profile" => profile["native_profile"],
    "interpretation" => "Same sequential inputs, budgets and capability policy. Provider aliases are not immutable snapshots. Stock model-specific prompts/adapters are retained; not a pure harness-only causal comparison.",
    "reasoning_selection" => profile.fetch("reasoning_effort") == "high" ? "High: supported middle option among low/high/max; no medium option exposed." : "Explicit medium effort, verified through the stock model adapter before inference.",
    "free_offer" => profile.fetch("free_only") ? "Free alias only; stop if unavailable, never silently replace it with a paid model." : nil
  }
  manifest["quota_policy"] = "Check Go model availability and all quota windows before each new observation; pause at 95% of any window until its reset. Free-only models bypass paid-quota gating. Checks and waiting are outside generation timing."
  manifest["next_stages"].unshift("Run serially under its approved schedule; retain completed observations at a quota or priority boundary. No alternate model unless separately authorized; no native evaluation overlaps generation.")
end
File.write(File.join(campaign, "campaign.json"), JSON.pretty_generate(manifest) + "\n")
dry = checked("ruby", File.join(runtime, "run.rb"), "--production", "--continue=#{batch}")
File.write(File.join(campaign, "production-dry-run.txt"), dry)
raise "Dry-run scope differs" unless dry.include?("Total number of experiments to run: 220") && ids.all? { |id| dry.include?(id) }
raise "Model, effort or budget differs" unless dry.include?("--model #{profile.fetch('model')} --variant #{profile.fetch('reasoning_effort')}") && dry.include?("Per-run wall clock limit: 240 minutes")
pilot = checked("ruby", File.join(runtime, "run.rb"), "--production", "--continue=#{batch}", "--run-ids=#{campaign}/preflight-ids.txt")
File.write(File.join(campaign, "preflight-dry-run.txt"), pilot)
raise "Pilot scope differs" unless pilot.include?("Total number of experiments to run: 4")
puts JSON.pretty_generate(manifest.slice("campaign_id", "expected_runs", "preflight_ids", "opencode_version", "source_commit", "persistent_results", "runtime_root", "generation_unit"))
puts "Campaign: #{campaign}"
