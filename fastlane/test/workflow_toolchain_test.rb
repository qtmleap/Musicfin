# 公開リポジトリは GitHub ホストの runner だけで動かし、ワークフローは検査・配信の 2 本と補助の 1 本に保つことを確かめる。
require "yaml"
require_relative "../lib/merge_verifier"

root = File.expand_path("../../.github", __dir__)
names = Dir.children(File.join(root, "workflows")).sort
raise "workflows must be integration.yaml, deployment.yaml and the retry.yaml helper only: #{names}" unless names == %w[deployment.yaml integration.yaml retry.yaml]

integration, deployment = %w[integration deployment].map { |name| YAML.load_file(File.join(root, "workflows/#{name}.yaml")).fetch("jobs") }
[integration, deployment].each do |jobs|
  jobs.each { |id, job| raise "#{id} must use a GitHub-hosted runner" unless %w[ubuntu-latest xcode-27].include?(job["runs-on"]) }
end

# 配信の検証が待つチェック名と、実際のジョブ名がずれると配信できなくなる。
required = MergeVerifier::REQUIRED.fetch(".github/workflows/integration.yaml")
job_names = integration.values.map { |job| job["name"] }
raise "required checks missing from integration.yaml: #{required - job_names}" unless (required - job_names).empty?

# 秘密を使うジョブは Xcode を環境変数で選び、資格情報より先に確定させる。
selects_xcode = ->(step) { step["uses"] == "./.github/actions/select-xcode" }
deploy = deployment.fetch("deploy")
raise "deploy must use xcode-27" unless deploy["runs-on"] == "xcode-27"
toolchain = deploy.fetch("steps").index(&selects_xcode)
raise "deploy must select Xcode" unless toolchain
raise "toolchain selection must precede secrets" if deploy["steps"].take(toolchain).any? { |s| s.to_s.include?("secrets.") }
%w[unit-tests ui-tests].each do |id|
  raise "#{id} must select Xcode" unless integration.fetch(id).fetch("steps").any?(&selects_xcode)
end

sources = Dir.glob(File.join(root, "{workflows,actions}/**/*.{yml,yaml}")).map { |path| File.read(path) }
raise "host-wide Xcode selection is not allowed" if sources.any? { |source| source.include?("xcode-select -s") }
raise "Xcode must be selected through DEVELOPER_DIR" unless File.read(File.join(root, "actions/select-xcode/action.yml")).include?('DEVELOPER_DIR=$xcode/Contents/Developer" >> "$GITHUB_ENV"')

# 公開リポジトリの cache は fork の PR から読めるので、非公開パッケージを含むものを保存しない。
raise "private packages must not be cached" if sources.any? { |source| source.include?("actions/cache@") }

# UI テストは PR の待ち時間に含めない。
raise "UI tests must be manual or scheduled" unless integration.fetch("ui-tests")["if"] == "github.event_name == 'workflow_dispatch' || github.event_name == 'schedule'"
puts "GitHub-hosted workflow requirements passed"
