require 'rails_helper'

begin
  require 'tdlib-ruby'
  Bot::TDBot
  td_load_error = nil
rescue LoadError => e
  td_load_error = e
end

if td_load_error
  RSpec.describe 'Bot::TDBot album support' do
    it 'requires tdlib-ruby' do
      skip td_load_error.message
    end
  end
else

  RSpec.describe Bot::TDBot do
    let(:dir) { Dir.mktmpdir('td-album-') }
    let(:bot) { described_class.new }

    before do
      allow(bot).to receive(:throttle!)
      described_class.message_send_outcomes.clear
    end
    after { FileUtils.remove_entry(dir) if Dir.exist?(dir) }

    def use_sender(sender)
      allow(sender).to receive(:with_upload_files).and_yield(sender)
      allow(bot).to receive(:message_sender).and_return(sender)
    end

    it 'accepts TDLib 1.8.65 link preview photos without an author' do
      wrapped = TD::Types.wrap(
        '@type' => 'linkPreviewTypePhoto',
        'photo' => {'@type' => 'photo', 'has_stickers' => false, 'minithumbnail' => nil, 'sizes' => []},
      )

      expect(wrapped.photo).to be_a(TD::Types::Photo)
    end

    it 'delegates album sending to tdlib-ruby message sender' do
      path = File.join(dir, 'photo.jpg')
      File.write(path, '')

      msg            = SymMash.new(chat: {id: 123})
      upload         = SymMash.new(fn_out: path, mime: 'image/jpeg')
      message        = double(id: 456, sending_state: nil)
      message_sender = double(send_media_album: [message])
      use_sender(message_sender)
      allow(bot).to receive(:finalize_sent_message)

      expect(bot.send_album(msg, 'caption', uploads: [upload])).to eq([message])
      expect(message_sender).to have_received(:send_media_album).with(
        123, [upload], caption: 'caption', parse_mode: 'MarkdownV2', timeout: 1_800
      )
      expect(bot).to have_received(:throttle!).with(123)
    end

    it 'builds generated audio with the TDLib inputMessageAudio shape' do
      path    = File.join(dir, 'audiobook.opus')
      caption = {'@type' => 'formattedText', 'text' => 'Caption', 'entities' => []}
      File.write(path, '')
      allow(bot.message_sender).to receive(:parse_markdown_text).with('Caption', nil).and_return(caption)

      content = bot.post_editor.send(
        :generated_message_content, 'audio', 'Caption', nil,
        { audio_path: path, duration: 34, title: 'Title', performer: 'Performer', copy: false }, bot.message_sender
      )

      expect(content).to eq(
        '@type'   => 'inputMessageAudio',
        'audio'   => {
          '@type'                 => 'inputAudio',
          'audio'                 => {'@type' => 'inputFileLocal', 'path' => path},
          'album_cover_thumbnail' => nil,
          'duration'              => 34,
          'title'                 => 'Title',
          'performer'             => 'Performer'
        },
        'caption' => caption
      )
    end

    it 'keeps generated media staged until TDLib finishes its edit' do
      path   = File.join(dir, 'audiobook.m4a')
      td     = double(on: nil)
      edited = double(id: 456)
      File.binwrite(path, 'audio')
      allow(bot).to receive(:td).and_return(td)
      allow(bot).to receive(:message_sender).and_return(TDBot::MessageSender.new(td, upload_root: dir))
      allow(bot).to receive(:with_rate_limit).and_yield
      allow(td).to receive(:edit_message_media) do |**params|
        staged = params[:input_message_content].dig('audio', 'audio', 'path')
        expect(staged).not_to eq(path)
        expect(File.binread(staged)).to eq('audio')
        double(value!: edited)
      end
      allow(bot.post_editor).to receive(:message_remote_file_id).with(edited).and_return('remote-id')

      result = bot.edit_generated_message(
        chat_id: 123, message_id: 456, type: :audio,
        audio_path: path, duration: 34, title: 'Title', performer: 'Performer'
      )

      expect(result).to eq(message_id: 456, remote_id: 'remote-id')
      expect(bot).to have_received(:throttle!)
      expect(Dir.children(dir)).to eq(['audiobook.m4a'])
    end

    it 'sends generated media to a typed forum topic' do
      td      = double('TD::Client')
      future  = double('future')
      message = double(id: 456)
      allow(bot).to receive(:td).and_return(td)
      allow(td).to receive(:send_message).and_return(future)
      allow(future).to receive(:value!).with(no_args).and_return(message)

      result = bot.post_editor.send(:send_message_content, 123, 42, {'@type' => 'inputMessageText'})

      expect(result).to be(message)
      expect(td).to have_received(:send_message) do |args|
        expect(args[:topic_id]).to be_a(TD::Types::MessageTopic::Forum)
        expect(args[:topic_id].forum_topic_id).to eq(42)
        expect(args).not_to have_key(:message_thread_id)
      end
    end

    it 'delegates long album sending with a truncated media caption' do
      path = File.join(dir, 'photo.jpg')
      File.write(path, '')

      msg            = SymMash.new(chat: {id: 123})
      text           = 'a' * (Bot::Caption::MEDIA_LIMIT + 1)
      upload         = SymMash.new(fn_out: path, mime: 'image/jpeg')
      message        = double(id: 456, sending_state: nil)
      message_sender = double(send_media_album: [message])
      use_sender(message_sender)
      allow(bot).to receive(:send_message)
      allow(bot).to receive(:finalize_sent_message)

      bot.send_album(msg, text, uploads: [upload])

      expect(bot).to have_received(:send_message).with(msg, text, parse_mode: 'MarkdownV2')
      expect(message_sender).to have_received(:send_media_album).with(
        123, [upload], caption: text.first(Bot::Caption::MEDIA_LIMIT), parse_mode: 'MarkdownV2', timeout: 1_800
      )
    end

    it 'delegates long single media sending with a truncated caption' do
      path = File.join(dir, 'video.mp4')
      File.write(path, '')

      msg            = SymMash.new(chat: {id: 123}, id: 1)
      text           = 'a' * (Bot::Caption::MEDIA_LIMIT + 1)
      message_sender = double
      use_sender(message_sender)
      allow(bot).to receive(:finalize_sent_message)
      allow(message_sender).to receive(:send_text).and_return(message_id: 1, text: text)
      allow(message_sender).to receive(:send_video).and_return(message_id: 2)
      described_class.message_send_outcomes[[123, 1]] = described_class::SendOutcome.new(message: double(id: 10))
      described_class.message_send_outcomes[[123, 2]] = described_class::SendOutcome.new(message: double(id: 20))

      bot.send_message(msg, text, type: :video, file_path: path)

      expect(message_sender).to have_received(:send_text).with(
        123, text, parse_mode: 'MarkdownV2', reply_to: 1, reply_markup: nil
      )
      expect(message_sender).to have_received(:send_video).with(
        123, text.first(Bot::Caption::MEDIA_LIMIT), reply_to: 1, video: path, thumb: nil
      )
    end

    it 'wraps TD message objects without passing them to SymMash' do
      message_class = Struct.new(:id) do
        def each_pair = raise('unexpected each_pair')
      end

      expect(bot.send(:message_response, message_class.new(123))).to eq(message_id: 123, id: 123)
    end

    describe 'upload scratch lifetime' do
      let(:td) { double(on: nil) }
      let(:msg) { SymMash.new(chat: { id: 123 }) }

      before do
        allow(bot).to receive(:td).and_return(td)
        allow(bot).to receive(:message_sender).and_return(TDBot::MessageSender.new(td, upload_root: dir))
      end

      it 'keeps the album files until all pending messages settle in the right chat' do
        source = File.join(dir, 'photo.jpg')
        File.binwrite(source, 'image')
        upload = SymMash.new(fn_out: source, mime: 'image/jpeg')
        state  = TD::Types::MessageSendingState::Pending.new(sending_id: 0)
        batch  = double(uploads: [upload, upload], caption: '')
        paths  = nil
        queued = [double(id: 1, sending_state: state), double(id: 2, sending_state: state)]
        allow(td).to receive(:send_message_album) do |**params|
          paths = params[:input_message_contents].map { |content| content.dig('photo', 'photo', 'path') }
          double(value!: double(messages: queued))
        end
        first_error = TD::Error.new(double(code: 400, message: 'failed to send photo'))
        described_class.message_send_outcomes[[123, 1]] = described_class::SendOutcome.new(error: first_error)
        described_class.message_send_outcomes[[321, 2]] = described_class::SendOutcome.new(message: double(id: 20))
        expect(bot).to receive(:sleep).with(0.1) do
          expect(paths.map { |path| File.binread(path) }).to eq(%w[image image])
          described_class.message_send_outcomes[[123, 2]] = described_class::SendOutcome.new(message: double(id: 200))
        end

        expect { bot.send_album_batch(msg, batch, 'MarkdownV2') }.to raise_error(first_error)
        expect(Dir.children(dir)).to eq(['photo.jpg'])
      end

      it 'holds generated video thumbnails only until TDLib reports success' do
        source = Rails.root.join('spec/fixtures/media/silent-1s.mp4').to_s
        allow(td).to receive(:send_message) do |**params|
          video = params[:input_message_content].fetch('video')
          expect(File.binread(video.dig('video', 'path'))).to eq(File.binread(source))
          expect(File.size(video.dig('thumbnail', 'thumbnail', 'path'))).to be_positive
          double(value: double(id: 2))
        end
        described_class.message_send_outcomes[[123, 2]] = described_class::SendOutcome.new(message: double(id: 200))

        expect(bot.send_message(msg, '', type: :video, file_path: source).message_id).to eq(200)
        expect(Dir.children(dir)).to be_empty
      end

      it 'cancels a timed-out send and releases the staged file' do
        stub_const('Bot::TDBot::MEDIA_SEND_TIMEOUT', 0)
        source = File.join(dir, 'source.txt')
        File.binwrite(source, 'document')
        path = nil
        allow(td).to receive(:send_message) do |**params|
          path = params[:input_message_content].dig('document', 'document', 'path')
          double(value: double(id: 2))
        end
        expect(td).to receive(:delete_messages).with(chat_id: 123, message_ids: [2], revoke: true) do
          expect(File.binread(path)).to eq('document')
          double(value!: true)
        end

        expect { bot.send_message(msg, '', type: :document, file_path: source) }.to raise_error(/timed out/)
        expect(Dir.children(dir)).to eq(['source.txt'])
      end

      it 'reports a failed cancellation without replacing the original timeout' do
        stub_const('Bot::TDBot::MEDIA_SEND_TIMEOUT', 0)
        source = File.join(dir, 'source.txt')
        File.binwrite(source, 'document')
        allow(td).to receive(:send_message).and_return(double(value: double(id: 2)))
        allow(td).to receive(:delete_messages).and_raise(IOError, 'connection closed')
        expect(bot).to receive(:warn).with('TDLib failed to cancel pending media sends: connection closed')

        expect { bot.send_message(msg, '', type: :document, file_path: source) }.to raise_error(/timed out/)
        expect(Dir.children(dir)).to eq(['source.txt'])
      end
    end
  end
end
