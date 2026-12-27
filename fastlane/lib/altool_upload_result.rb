# frozen_string_literal: true

# Xcode 27 の altool は、中断した転送を再開するための控えが無いだけでも `ERROR:` の行を出す。
# fastlane は終了コードに関係なくその行を失敗と数えるので、成功したアップロードまで落ち、配信の記録が残らない。
# fastlane に依存する定数は install! まで触らず、Bundler の外の単体テストからも読み込めるようにする。
module AltoolUploadResult
  RESUME_STATE_MISSING = /ERROR:.*Failed to create URL for 'CDUploaderStateInfoResumeFilePath'/
  UPLOAD_SUCCEEDED = /UPLOAD SUCCEEDED with no errors/

  module Executor
    def execute(command, hide_output)
      @resume_state_warning = nil
      @upload_succeeded = false
      result = super
      return result if @resume_state_warning.nil? || @upload_succeeded

      # 成功の宣言が無いまま見逃すと本物の失敗を隠すので、読み飛ばした行を失敗として戻す。
      @errors << @resume_state_warning
      false
    end

    private

    def parse_line(line, hide_output)
      @upload_succeeded = true if line.match?(UPLOAD_SUCCEEDED)
      return super unless line.match?(RESUME_STATE_MISSING)

      @resume_state_warning = line.strip
    end
  end

  # lane を何度実行しても 1 回だけ差し込まれるよう、二重の prepend は Ruby に任せる。
  def self.install!(executor)
    executor.prepend(Executor)
  end
end
