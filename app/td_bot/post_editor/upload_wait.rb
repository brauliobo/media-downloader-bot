module TDBot
  class PostEditor
    module UploadWait
      private

      def wait_uploaded_message(chat_id, message)
        bot.send(:finish_media_messages, chat_id, [message]).first
      end

      def message_file(message)
        content = message&.content
        case content
        when TD::Types::MessageContent::Audio
          content.audio.audio
        when TD::Types::MessageContent::Video
          content.video.video
        when TD::Types::MessageContent::Document
          content.document.document
        end
      end

      def message_remote_file_id(message)
        message_file(message)&.remote&.id
      end
    end
  end
end
