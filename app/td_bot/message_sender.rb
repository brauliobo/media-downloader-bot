module TDBot
  class MessageSender < TD::MessageSender
    def initialize(client, upload_root: ENV.fetch('RUNTIME_DIRECTORY') { Utils::Tmp.root })
      super(client)
      @upload_root = upload_root
    end

    def with_upload_files
      Utils::Tmp.dir('td-upload-', @upload_root) do |dir|
        sender = dup
        sender.upload_directory = dir
        yield sender
      end
    end

    protected

    def upload_directory=(dir)
      @file_manager = UploadFiles.new(client, dir)
    end

    private

    def generate_video_thumbnail(path) = file_manager.video_thumbnail(path)
  end
end
