module Audiobook
  class EpubPosts
    def initialize(manager, chat_id)
      @manager = manager
      @chat_id = chat_id
    end

    def scan(backfill: false, message_id: nil)
      sources = history('document').select { |post| epub?(post) }.index_by { |post| post[:id] }
      history('audio').filter_map do |post|
        source = sources[post[:reply_to_message_id]]
        next unless source && (!message_id || source[:id] == message_id)

        message = incoming(post[:id])
        next :covered if message.audio.album_cover_thumbnail
        next :missing unless backfill

        update(message, source)
      end.tally
    end

    private

    def history(filter) = Bot::ChatHistory.fetch(@manager, chat_id: @chat_id, filter: filter)

    def incoming(id) = @manager.incoming_message(chat_id: @chat_id, message_id: id)

    def epub?(post)
      media = post.fetch(:media)
      SourceFormats.document_kind(file_name: media[:file_name], mime_type: media[:mime_type]) == :epub
    end

    def download(media)
      path = @manager.download_file(media)
      path if File.file?(path)
    end

    def update(message, source)
      Utils::Tmp.dir('epub-cover-') do |dir|
        File.chmod(0o711, dir)
        path = download(incoming(source[:id]).document) or next :unavailable
        thumb = EpubCover.from_file(path)&.thumbnail(dir: dir, base: 'book')
        next :no_cover unless thumb

        audio = message.audio
        local = download(audio) or next :unavailable
        file  = File.join(dir, File.basename(audio.file_name))
        FileUtils.cp(local, file)
        raise 'Incomplete audio download' unless File.size(file) == audio.file_size

        File.chmod(0o644, file, thumb)
        @manager.edit_generated_message(
          chat_id: @chat_id, message_id: message.id, type: :audio, text: Bot::MsgHelpers.me(message.text.to_s),
          file_path: file, thumbnail_path: thumb, copy: false,
          title: audio.title, performer: audio.performer, duration: audio.duration
        )
        verify(message, incoming(message.id))
        :updated
      end
    end

    def verify(before, after)
      raise 'Telegram did not retain the cover' unless after.audio.album_cover_thumbnail
      raise 'Audiobook metadata changed' unless metadata(before) == metadata(after)
    end

    def metadata(message)
      audio = message.audio.values_at(:file_name, :file_size, :title, :performer, :duration)
      [message.id, message.reply_to_message_id, message.text, audio]
    end
  end
end
