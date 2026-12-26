# QuantumLeap を解決できる Xcode 27 と、self-hosted だけで動かす前提がワークフローから外れないことを確かめる。
require "yaml"
root = File.expand_path("../../.github/workflows", __dir__)
integration, deployment = %w[integration deployment].map { |name| YAML.load_file(File.join(root, "#{name}.yaml")).fetch("jobs") }
xcode27 = %w[self-hosted macos arm64 xcode-27]
[integration, deployment].each do |jobs|
  jobs.each { |id, job| raise "#{id} must be self-hosted" unless Array(job["runs-on"]).include?("self-hosted") }
end
raise "build must use the Xcode 27 runner" unless integration.fetch("build")["runs-on"] == xcode27
deploy = deployment.fetch("deploy")
raise "deploy must use the Xcode 27 runner" unless deploy["runs-on"] == xcode27
toolchain = deploy.fetch("steps").index { |s| s["uses"].to_s.start_with?("qtmleap/actions/actions/apple-toolchain@") }
raise "deploy must verify the toolchain" unless toolchain
raise "deploy must verify Xcode 27" unless deploy["steps"][toolchain].dig("with", "developer-dir") == "/Applications/Xcode_27.app/Contents/Developer"
# 想定外のツールチェーンでは、資格情報に触れる前に止める。
raise "toolchain check must precede secrets" if deploy["steps"].take(toolchain).any? { |s| s.to_s.include?("secrets.") }
puts "Self-hosted Xcode 27 workflow requirements passed"
