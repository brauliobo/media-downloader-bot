require 'optparse'

module Audiobook
  class EpubCommand
    def initialize(manager, output: $stdout)
      @manager = manager
      @output  = output
      @out     = Rails.root.join('tmp/epub').to_s
      @stamp   = EpubScrubber::STAMP
    end

    def run(argv)
      command, *files = parser.parse(argv)
      case command
      when 'scrub', 'cover'
        abort parser.help if files.empty?
        FileUtils.mkdir_p(@out)
        files.each { |file| command == 'scrub' ? scrub(file) : cover(file) }
      when 'post', 'audit', 'backfill'
        abort parser.help if @chat.blank? || files.any? || (command == 'post' && !@message)

        chat_id = ChatResolver.new(@manager, @output).chat_id(@chat)
        return post(chat_id) if command == 'post'

        counts = EpubPosts.new(@manager, chat_id).scan(backfill: command == 'backfill', message_id: @message)
        @output.puts counts.merge(total: counts.values.sum).to_json
        exit 1 if counts[:unavailable]
      else
        abort parser.help
      end
    end

    private

    def parser
      OptionParser.new do |o|
        o.banner = <<~USAGE
          Usage: bin/epub COMMAND [options]
            scrub FILE...                      Remove a distributor stamp from local EPUBs
            post --chat CHAT --message ID      Scrub one Telegram EPUB in place
            cover FILE...                      Extract local cover thumbnails
            audit --chat CHAT [--message ID]   Count covered and missing audiobook thumbnails
            backfill --chat CHAT [--message ID]  Add missing covers to EPUB audio replies only
        USAGE
        o.on('--out DIR', 'Local output directory') { |dir| @out = dir }
        o.on('--stamp REGEX', 'Paragraph text to remove') { |pattern| @stamp = Regexp.new(pattern) }
        o.on('--chat CHAT', 'Telegram chat id or title') { |chat| @chat = chat }
        o.on('--message ID', Integer, 'Source EPUB message id') { |id| @message = id }
      end
    end

    def cover(file)
      image = EpubCover.from_file(file)
      @output.puts image ? image.thumbnail(dir: @out, base: File.basename(file, '.*')) : 'no cover'
    end

    def scrub(src)
      dest    = File.join(@out, File.basename(src))
      removed = EpubScrubber.call(src, dest, stamp: @stamp)
      @output.puts "#{File.basename(src)}: removed=#{removed}"
      dest if removed.positive?
    end

    def post(chat_id)
      FileUtils.mkdir_p(@out)
      message = @manager.chat_message(chat_id: chat_id, message_id: @message)
      dest    = scrub(@manager.download_file(message.dig(:media, :file_id)))
      if dest
        @manager.edit_generated_message(chat_id: chat_id, message_id: @message, text: message[:text],
                                        type: 'document', file_path: dest)
      end
      @output.puts dest ? 'edited' : 'nothing to edit'
    end
  end
end
