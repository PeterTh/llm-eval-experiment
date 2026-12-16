# frozen_string_literal: true
require "json"
require "net/http"
require "time"
require_relative "opencode_harness"

# Read-only Go admission checks, always outside generation timing. Does not
# enable balance fallback, change workspace settings, or select another model.
module OpenCodeGo
  Invalid = OpenCodeHarness::Invalid
  MAX_WINDOW_PERCENT = 95
  module_function

  def check(auth_file:, model:, requester: nil, now: Time.now)
    profile = OpenCodeHarness.route_profile(model)
    raise Invalid, "Unapproved Go model" unless profile["access"] == "opencode-go"
    auth = OpenCodeHarness.credential(auth_file, model: model)
    requester ||= ->(path) { request(path, auth.fetch("opencode-go").fetch("key")) }
    data = requester.call("/zen/go/v1/usage")
    models = requester.call("/inference/go/v1/models").fetch("data")
    model_id = model.split("/", 2).last
    matches = models.select { |entry| entry["id"] == model_id }
    raise Invalid, "Missing or ambiguous Go model: #{model_id}" unless matches.one?
    published = matches.first
    verify_catalog!(published, profile)
    windows = validate_usage(data.fetch("usage"))
    free = profile.fetch("free_only")
    raise Invalid, "Free-only route changed" if free && !model_id.end_with?("-free")
    blocked = free ? [] : windows.select { |_, value| value.fetch("status") != "ok" || value.fetch("percent") >= MAX_WINDOW_PERCENT }.keys
    resume = blocked.map { |name| Time.iso8601(windows.fetch(name).fetch("resetsAt")) }.max
    report = { "checked_at" => now.utc.iso8601, "model" => model, "free_only" => free,
      "available" => true, "usage" => windows, "maximum_window_percent" => MAX_WINDOW_PERCENT,
      "blocked_windows" => blocked, "allowed" => blocked.empty?, "resume_not_before" => resume && (resume + 60).utc.iso8601 }
    # A stable alias and the pinned client's bundled display metadata do not
    # identify a release. Retain the checked public mapping at admission time.
    if profile["catalog_contract"]
      report["catalog"] = published.slice("id", "canonical_id", "release_date", "recommended_api", "limit")
    end
    report
  rescue KeyError, JSON::ParserError, ArgumentError, TypeError => e
    raise Invalid, "Invalid Go access response: #{e.message}"
  end

  def verify_catalog!(published, profile)
    contract = profile["catalog_contract"]
    return unless contract
    api = contract.fetch("recommended_api")
    raise Invalid, "Published model identity or API changed" unless published["canonical_id"] == contract.fetch("canonical_id") &&
      published["recommended_api"] == api && published.dig("api", api, "base_url") == contract.fetch("base_url") &&
      published.dig("api", api, "sdk", "aisdk") == contract.fetch("sdk")
    if contract["release_date"]
      raise Invalid, "Published release changed" unless published["release_date"] == contract.fetch("release_date")
      raise Invalid, "Tool calling unavailable" unless published.dig("capabilities", "tools", "supported") == true
    end
    raise Invalid, "Published model limits changed" unless published["limit"] == contract.slice("context", "output")
    raise Invalid, "Published reasoning effort is unavailable" unless
      published.dig("capabilities", "reasoning", "effort")&.include?(profile.fetch("reasoning_effort"))
    if profile.fetch("free_only")
      prices = [published.dig("cost", "text", "input", "price"), published.dig("cost", "text", "output", "price"),
        published.dig("cost", "text", "input", "cache", "read")]
      raise Invalid, "Free model pricing changed or is unavailable" unless prices.all? { |price| price.is_a?(Numeric) && price.zero? }
    end
  end

  def validate_usage(usage)
    %w[rolling weekly monthly].to_h do |name|
      window = usage.fetch(name)
      percent = window.fetch("percent")
      raise Invalid, "Invalid Go #{name} percentage" unless percent.is_a?(Numeric) && percent.finite? && percent >= 0
      raise Invalid, "Invalid Go #{name} status" unless %w[ok rate-limited].include?(window.fetch("status"))
      Time.iso8601(window.fetch("resetsAt"))
      [name, window.slice("status", "percent", "resetsAt")]
    end
  end

  def request(path, key)
    uri = URI("https://opencode.ai#{path}")
    message = Net::HTTP::Get.new(uri)
    message["Authorization"] = "Bearer #{key}"
    message["User-Agent"] = "llm-eval-opencode-go-admission/1.0"
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) { |http| http.request(message) }
    # Never include request headers, credentials, or an unfiltered error body.
    raise Invalid, "Go access check #{path} returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    JSON.parse(response.body)
  end
end
