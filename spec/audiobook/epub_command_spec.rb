require 'rails_helper'
require_relative '../support/epub_fixture'

RSpec.describe Audiobook::EpubCommand do
  include EpubFixture

  let(:output)  { StringIO.new }
  let(:manager) { double('Telegram manager') }
  let(:source)  { epub_with_cover(@dir, :manifest) }
  let(:audio) do
    SymMash.new(id: 3, reply_to_message_id: 1, text: 'Book', audio: {
      file_name: 'book.m4a', file_size: 5, title: 'Book', performer: 'Alice', duration: 42
    })
  end

  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  def command(*args)
    described_class.new(manager, output: output).run(args)
  end

  def scan(action, *args)
    command(action, '--chat', 'Books', *args)
    JSON.parse(output.string)
  end

  it 'scrubs a local copy without changing the original' do
    dir = File.join(@dir, 'clean')
    original = File.binread(source)
    command('scrub', source, '--stamp', 'Chapter', '--out', dir)

    expect(File.binread(source)).to eq(original)
    expect(File).to exist(File.join(dir, 'book.epub'))
  end

  it 'only edits a post when the scrubber removed a stamp' do
    dir = File.join(@dir, 'clean')
    allow(manager).to receive(:chat_message).with(chat_id: -1, message_id: 1)
      .and_return(media: { file_id: 2 }, text: 'Book')
    allow(manager).to receive(:download_file).with(2).and_return(source)
    expect(manager).to receive(:edit_generated_message).once.with(
      chat_id: -1, message_id: 1, text: 'Book', type: 'document', file_path: File.join(dir, 'book.epub')
    )
    args = ['post', '--chat', '-1', '--message', '1', '--out', dir]
    command(*args)
    command(*args, '--stamp', 'Chapter')
  end

  it 'extracts local thumbnails without contacting Telegram' do
    command('cover', source, '--out', @dir)
    expect(File.binread(output.string.strip, 3)).to eq("\xff\xd8\xff".b)
  end

  context 'with audio replies to an EPUB and a PDF' do
    before do
      allow(manager).to receive(:list_chats).and_return([{ title: 'Books', id: -1 }])
      allow(manager).to receive(:chat_messages) do |chat_id:, filter:, **|
        expect(chat_id).to eq(-1)
        if filter == 'document'
          [{ id: 1, media: { file_name: 'book.EPUB' } }, { id: 2, media: { file_name: 'book.pdf' } }]
        else
          [{ id: 4, reply_to_message_id: 2 }, { id: 3, reply_to_message_id: 1 }]
        end
      end
      allow(manager).to receive(:incoming_message).with(chat_id: -1, message_id: 3).and_return(audio)
    end

    it 'audits without downloading, editing, or double counting an overlapping page' do
      expect(scan('audit')).to eq('missing' => 1, 'total' => 1)
    end

    it 'limits the scan to the requested source' do
      expect(scan('backfill', '--message', '2')).to eq('total' => 0)
    end

    it 'skips existing covers' do
      audio.audio.album_cover_thumbnail = { width: 120 }
      expect(scan('backfill')).to eq('covered' => 1, 'total' => 1)
    end

    context 'when adding a cover' do
      let(:file) { File.join(@dir, 'download') }

      before do
        allow(manager).to receive(:incoming_message).with(chat_id: -1, message_id: 1).and_return(SymMash.new(document: 1))
        allow(manager).to receive(:download_file).with(1).and_return(source)
        allow(manager).to receive(:download_file).with(audio.audio).and_return(file)
      end

      it 'reuploads the same audio, verifies the edit and removes staged files' do
        File.write(file, 'audio')
        staged = nil
        expect(manager).to receive(:edit_generated_message).once do |**params|
          expect(params).to include(type: :audio, message_id: 3, title: 'Book', performer: 'Alice', duration: 42)
          staged = params.fetch(:file_path)
          expect(File.read(staged)).to eq('audio')
          expect(File).to exist(params.fetch(:thumbnail_path))
          audio.audio.album_cover_thumbnail = { width: 120 }
        end
        expect(scan('backfill')).to eq('updated' => 1, 'total' => 1)
        expect(File).not_to exist(staged)
      end

      it 'reports a missing cached download and exits unsuccessfully' do
        expect { scan('backfill') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        expect(JSON.parse(output.string)).to eq('unavailable' => 1, 'total' => 1)
      end
    end
  end
end
