# 自動の再実行が権限と対象を広げず、配信側の確認が資格情報より先に残っていることを確かめる。
require "yaml"
require_relative "../lib/deployment_policy"

workflows = File.expand_path("../../.github/workflows", __dir__)
load_workflow = ->(name) { YAML.load_file(File.join(workflows, name)) }
retry_workflow, deployment, integration = %w[retry.yaml deployment.yaml integration.yaml].map(&load_workflow)

# YAML 1.1 では on が true になる。
raise "retry must run only after Integration or Deployment completes" unless retry_workflow[true] ==
  { "workflow_run" => { "workflows" => [integration["name"], deployment["name"]], "types" => ["completed"] } }
raise "retry must have no default permissions" unless retry_workflow["permissions"] == {}
raise "retry must have one job" unless retry_workflow["jobs"].keys == ["retry"]
job = retry_workflow["jobs"]["retry"]
raise "retry must run on Linux" unless job["runs-on"] == "ubuntu-latest"
raise "retry permissions changed" unless job["permissions"] == { "actions" => "write", "checks" => "read", "pull-requests" => "read" }
raise "retry must not check out or run code" unless job["steps"].size == 1 && job["steps"].first["uses"].match?(%r{\Aqtmleap/actions/actions/retry-unacquired@[0-9a-f]{40}\z})
raise "retry inputs changed" unless job["steps"].first["with"] == {
  "github-token" => "${{ github.token }}", "run-id" => "${{ github.event.workflow_run.id }}",
  "run-attempt" => "${{ github.event.workflow_run.run_attempt }}",
  "workflows" => ".github/workflows/integration.yaml #{DeploymentPolicy::WORKFLOW}", "per-branch-workflows" => ".github/workflows/integration.yaml", "runner-label" => DeploymentPolicy::RUNNER_LABEL
}
raise "retry must not read secrets" if File.read(File.join(workflows, "retry.yaml")).include?("secrets.")

# 再実行が他の run を取り消さないことは、API の確認ではなく GitHub の順番待ちで守る。
raise "deployments must queue without evicting each other" unless deployment["concurrency"] ==
  { "group" => "musicfin-deployment", "cancel-in-progress" => false, "queue" => "max" }
raise "integration reruns must not share the group of first attempts" unless integration["concurrency"] == {
  "group" => "integration-${{ github.event_name }}-${{ github.event_name == 'push' && github.sha || github.ref }}" \
             "${{ github.run_attempt > 1 && format('-rerun-{0}', github.run_id) || '' }}",
  "cancel-in-progress" => true
}

verify, deploy = deployment.fetch("jobs").values_at("verify", "deploy")
# 条件を付けると、失敗したジョブだけの再実行でも deploy が飛ばされる (2 回目以降の拒否は共通の検証スクリプトが行う)。
raise "verify must not have a condition" if verify.key?("if")
raise "deploy must require the preserved verify result" unless deploy["if"] == "success() && !cancelled() && needs.verify.result == 'success'"
# ジョブ名やラベルがずれると、以前の試行を見つけられず再実行できなくなる。
raise "deploy job name and policy differ" unless deploy["name"] == DeploymentPolicy::DEPLOY_JOB
raise "deploy runner and policy differ" unless deploy["runs-on"] == DeploymentPolicy::RUNNER_LABEL
raise "deploy permissions must be read-only" unless deploy["permissions"] == { "contents" => "read", "actions" => "read", "checks" => "read" }

steps = deploy.fetch("steps")
operation = ->(name) { steps.index { |step| step.dig("with", "operation") == name } }
guard, authorize, release = %w[authorize-attempt authorize release-ios].map(&operation)
first_secret = steps.index { |step| step.to_s.include?("secrets.") }
raise "rerun guard must precede authorization and every secret" unless guard && authorize && first_secret && guard < authorize && authorize < first_secret
[guard, authorize, release].each do |index|
  raise "#{steps[index]['name']} cannot check earlier attempts" unless steps[index].dig("env", "GITHUB_TOKEN") == "${{ github.token }}"
  raise "#{steps[index]['name']} must not be optional" if steps[index].key?("if") || steps[index].key?("continue-on-error")
end
puts "Retry workflow and rerun guard requirements passed"
