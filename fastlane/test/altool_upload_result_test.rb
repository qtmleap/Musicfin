# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/altool_upload_result"

class AltoolUploadResultTest < Minitest::Test
  # 失敗した配信ジョブのログに残っていた行をそのまま使う。
  RESUME = "2026-12-27 09:07:18.160 \e[1m\e[31mERROR: [ContentDelivery.Uploader.79C6C392C0] Failed to create URL for " \
           "'CDUploaderStateInfoResumeFilePath'. The file doesn’t exist. (4) The file doesn’t exist.\e[0m"
  SUCCEEDED = "UPLOAD SUCCEEDED with no errors"
  REJECTED = "ERROR: [ContentDelivery.Uploader] The bundle version must be higher than the previously uploaded version."

  # fastlane 2.239.0 の AltoolTransporterExecutor と同じ判定だけを持つ代役。
  def make_executor(lines, exit_status: 0)
    parent = Class.new do
      attr_reader :errors

      define_method(:execute) do |_command, hide_output|
        @errors = []
        lines.each { |line| parse_line(line, hide_output) }
        @errors << "non-zero exit status: #{exit_status}" unless exit_status.zero?
        @errors.empty?
      end

      private

      def parse_line(line, _hide_output)
        @errors << Regexp.last_match(1) if line =~ /(?:\*\*\*\s*)?ERROR:\s+(.+)/i
      end
    end
    2.times { AltoolUploadResult.install!(parent) }
    parent.new
  end

  def test_successful_upload_ignores_the_missing_resume_state
    executor = make_executor([RESUME, SUCCEEDED])
    assert executor.execute("altool", false)
    assert_empty executor.errors
  end

  def test_missing_resume_state_without_success_still_fails
    executor = make_executor([RESUME])
    refute executor.execute("altool", false)
    assert_equal 1, executor.errors.size
  end

  def test_other_errors_and_exit_status_still_fail
    refute make_executor([RESUME, REJECTED]).execute("altool", false)
    refute make_executor([RESUME, REJECTED, SUCCEEDED]).execute("altool", false)
    refute make_executor([RESUME, SUCCEEDED], exit_status: 1).execute("altool", false)
  end

  # 同じ実体を使い回しても、前の成功を次の失敗へ持ち越さない。
  def test_state_is_reset_between_uploads
    lines = [RESUME, SUCCEEDED]
    executor = make_executor(lines)
    assert executor.execute("altool", false)
    lines.pop
    refute executor.execute("altool", false)
  end

  def test_installed_fastlane_keeps_the_patched_methods
    begin
      require "fastlane_core"
    rescue LoadError
      skip "fastlane is not installed"
    end
    executor = FastlaneCore::AltoolTransporterExecutor
    assert executor.method_defined?(:execute)
    assert executor.private_method_defined?(:parse_line)
  end

  def test_fastfile_installs_before_uploading_and_leaves_the_lockfile_alone
    source = File.read(File.expand_path("../Fastfile", __dir__))
    install = source.index("AltoolUploadResult.install!")
    refute_nil install
    assert_operator install, :<, source.index("upload_to_testflight(")
    refute_includes source, "package_resolved"
  end
end
