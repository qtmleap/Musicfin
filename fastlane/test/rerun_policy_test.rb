# frozen_string_literal: true
# 再実行の可否を、本物の共通コードと偽の GitHub API で確かめる。配信もネットワークも使わない。
require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"
require "uri"
require_relative "../lib/deployment_policy"

class RerunPolicyTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  SHA = "a" * 40
  RUN = 500
  TIMEOUT = "The job was not acquired by Runner of type hosted even after multiple attempts"

  class FakeApi
    attr_reader :requests

    def initialize(&answer)
      @answer = answer
      @requests = []
    end

    def get(path)
      @requests << path
      JSON.parse(JSON.generate(@answer.call(path)))
    end
  end

  def setup
    @env = {
      "GITHUB_ACTIONS" => "true", "RUNNER_ENVIRONMENT" => "github-hosted", "GITHUB_EVENT_NAME" => "push",
      "GITHUB_REPOSITORY" => DeploymentPolicy::REPOSITORY, "GITHUB_REF" => "refs/heads/develop",
      "GITHUB_WORKFLOW_REF" => "#{DeploymentPolicy::REPOSITORY}/#{DeploymentPolicy::WORKFLOW}@refs/heads/develop",
      "GITHUB_RUN_ATTEMPT" => "2", "GITHUB_RUN_ID" => RUN.to_s, "GITHUB_SHA" => SHA, "GITHUB_TOKEN" => "fixture-token",
      "MUSICFIN_VERIFIED_SHA" => SHA, "MUSICFIN_VERIFIED_PR" => "7"
    }
    @run = { id: RUN, run_attempt: 2, run_number: 35, workflow_id: 9, status: "in_progress", path: DeploymentPolicy::WORKFLOW,
             event: "push", created_at: "2026-12-29T07:32:35Z", head_branch: "develop", head_sha: SHA, repository: { full_name: DeploymentPolicy::REPOSITORY } }
    @deploys = { 1 => { runner_id: 0, runner_name: "", steps: [], conclusion: "cancelled" } }
    @verify = "success"
    @notes = [TIMEOUT]
    @newer = []
    @hidden_runs = 0
    @served_attempt = ->(attempt) { attempt }
    @failure = nil
    @api = FakeApi.new { |path| answer(path) }
  end

  def answer(path)
    raise SharedCI::HostedRunner::Error, "GitHub API returned 500" if @failure && path.include?(@failure)
    case path
    when %r{/attempts/(\d+)/jobs\?}
      attempt = @served_attempt.call(Regexp.last_match(1).to_i)
      verify = { id: attempt * 10, name: "Verify merge", conclusion: @verify, runner_id: 3, runner_name: "GitHub Actions 3", steps: [{}], labels: ["ubuntu-latest"] }
      deploy = { id: attempt * 10 + 1, name: DeploymentPolicy::DEPLOY_JOB, labels: ["xcode-27"] }.merge(@deploys.fetch(attempt))
      { total_count: 2, jobs: [verify, deploy].map { |job| { run_id: RUN, run_attempt: attempt, status: "completed" }.merge(job) } }
    when %r{/check-runs/\d+/annotations\?} then @notes.map { |message| { message: message } }
    when %r{/workflows/9/runs\?}
      # GitHub と同じく、要求にある絞り込みだけを適用する。
      query = URI.decode_www_form(path.split("?", 2).last).to_h
      runs = @newer.map { |run| { head_branch: "develop", event: "push" }.merge(run) } + [@run]
      runs = runs.select { |run| [nil, run[:head_branch]].include?(query["branch"]) && [nil, run[:event]].include?(query["event"]) }
      { total_count: runs.length + @hidden_runs, workflow_runs: runs }
    when %r{/actions/runs/#{RUN}\z} then @run
    else raise "Unexpected API request: #{path}"
    end
  end

  def policy
    api = @api
    DeploymentPolicy.dup.tap { |copy| copy.define_singleton_method(:rerun_api) { |_, _| api } }
  end

  def authorize = policy.environment!(lane: :beta, env: @env)

  def assert_denied(pattern = //)
    error = assert_raises(DeploymentPolicy::Error) { authorize }
    assert_match pattern, error.message
  end

  def test_first_attempt_needs_neither_a_token_nor_the_api
    @env["GITHUB_RUN_ATTEMPT"] = "1"
    @env.delete("GITHUB_TOKEN")
    assert_equal "develop", authorize
    assert_empty @api.requests
  end

  def test_rerun_after_only_timeouts_is_accepted
    assert_equal "develop", authorize
    @env["GITHUB_RUN_ATTEMPT"] = "3"
    @run[:run_attempt] = 3
    @deploys[2] = @deploys[1].dup
    assert_equal "develop", authorize
  end

  def test_human_cancel_is_denied
    @notes = ["The run was canceled by @someone."]
    assert_denied(/may have started/)
  end

  def test_deploy_that_started_and_was_cancelled_or_failed_is_denied
    %w[cancelled failure success].each do |conclusion|
      @deploys[1] = { runner_id: 7, runner_name: "GitHub Actions 7", steps: [{ name: "Set up job" }], conclusion: conclusion }
      assert_denied(/may have started/)
    end
  end

  def test_an_early_started_attempt_is_not_hidden_by_a_later_timeout
    @env["GITHUB_RUN_ATTEMPT"] = "3"
    @run[:run_attempt] = 3
    @deploys[2] = @deploys[1].dup
    @deploys[1] = @deploys[1].merge(runner_id: 7, runner_name: "GitHub Actions 7")
    assert_denied(/Attempt 1 may have started/)
  end

  def test_every_api_failure_is_denied
    ["/actions/runs/#{RUN}", "/attempts/1/jobs", "/annotations", "/workflows/9/runs"].each do |path|
      @failure = path
      assert_denied(/500/)
    end
  end

  def test_superseded_run_is_denied
    @newer = [{ id: 501, run_number: 36 }]
    assert_denied(/newer run/)
  end

  # 試行 2 がアップロードしたのに、API が試行 1 の古い記録を返した場合。
  def test_stale_records_of_another_attempt_are_denied
    @env["GITHUB_RUN_ATTEMPT"] = "3"
    @run[:run_attempt] = 3
    @served_attempt = ->(_) { 1 }
    assert_denied(/another attempt/)
  end

  def test_a_history_that_hides_a_run_is_denied
    @hidden_runs = 1
    assert_denied(/Incomplete/)
  end

  # 待ち行列で新しい配信の後ろに並んだ古い再実行は、新しい版の後から配信しない。
  def test_older_rerun_after_a_newer_deployment_finished_is_denied
    @newer = [{ id: 501, run_number: 36, status: "completed", conclusion: "success" }]
    assert_denied(/newer run/)
  end

  # develop の #35 が Mac を得られず、master の #36 が同じ TestFlight アプリへ配信した後の再実行。
  def test_develop_rerun_after_a_newer_master_deployment_is_denied
    @newer = [{ id: 501, run_number: 36, head_branch: "master", status: "completed", conclusion: "success" }]
    assert_denied(/newer run/)
  end

  def test_run_identity_must_match_this_job
    { run_attempt: 3, head_sha: "b" * 40, head_branch: "master", path: ".github/workflows/integration.yaml", event: "workflow_dispatch" }.each do |key, value|
      original = @run[key]
      @run[key] = value
      assert_denied
      @run[key] = original
    end
  end

  def test_missing_inputs_are_denied_before_any_request
    { "GITHUB_TOKEN" => ["", nil], "GITHUB_RUN_ID" => ["", nil, "0", "1/../2"], "GITHUB_RUN_ATTEMPT" => ["", nil, "0", "-1", "2x", "100"] }.each do |name, values|
      values.each do |value|
        original = @env[name]
        @env[name] = value
        assert_denied
        @env[name] = original
      end
    end
    assert_empty @api.requests
  end

  def test_a_claimed_proof_in_the_environment_changes_nothing
    @deploys[1] = @deploys[1].merge(runner_id: 7, runner_name: "GitHub Actions 7")
    @env.merge!("MUSICFIN_RERUN_PROOF" => "true", "MUSICFIN_RERUN_ALLOWED" => "1", "GITHUB_RUN_NUMBER" => "1")
    assert_denied(/may have started/)
  end

  # アップロード直前の確認も同じ判定を通るので、途中で新しい配信が始まれば止まる。
  def test_upload_revalidation_reads_the_records_again
    current = policy
    current.environment!(lane: :beta, env: @env)
    @newer = [{ id: 501, run_number: 36 }]
    assert_raises(DeploymentPolicy::Error) { current.verify_current!(repo_root: ROOT, sha: SHA, env: @env) }
  end

  def test_archive_does_not_receive_the_api_token
    inside = nil
    DeploymentPolicy.without_credentials(@env) { inside = @env.dup }
    refute inside.key?("GITHUB_TOKEN")
    assert_equal "fixture-token", @env["GITHUB_TOKEN"]
  end

  def test_adapter_denies_an_unproven_rerun_without_bundler
    env = @env.merge("GITHUB_TOKEN" => nil, "PATH" => "/usr/bin:/bin")
    output, status = Open3.capture2e(env, RbConfig.ruby, File.join(ROOT, "fastlane/adapter.rb"), "authorize-attempt")
    refute status.success?
    assert_includes output, "再実行"
    _, first = Open3.capture2e(env.merge("GITHUB_RUN_ATTEMPT" => "1"), RbConfig.ruby, File.join(ROOT, "fastlane/adapter.rb"), "authorize-attempt")
    assert first.success?
  end
end
