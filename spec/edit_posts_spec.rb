require 'rails_helper'

RSpec.describe EditPosts do
  let(:post) do
    { id: 2, type: 'document', media: { kind: 'document', file_id: 3, file_name: 'book.txt', mime_type: 'text/plain' } }
  end
  let(:manager) { double('manager', chat_messages: [post]) }
  let(:output) { StringIO.new }

  around { |example| Dir.mktmpdir('edit-posts-') { |dir| @dir = dir; example.run } }

  before do
    allow(manager).to receive(:download_file) do |_, dir:|
      File.join(dir, 'book.txt').tap { |path| File.write(path, 'A short book.') }
    end
  end

  def run_edit(*options, tmpdir: @dir)
    options << "tmpdir=#{tmpdir}" if tmpdir
    described_class.new(['chat=1', 'all=1', 'onlyyml', *options], manager: manager, output: output).run
  end

  it 'keeps regenerated media through the edit and removes it afterward' do
    expect(manager).to receive(:edit_generated_message) do |file_path:, **|
      expect(File.read(file_path)).to include('A short book.')
    end

    run_edit('apply=1')

    expect(Dir.children(@dir)).to be_empty
  end

  it 'removes regenerated media when editing fails' do
    expect(manager).to receive(:edit_generated_message).and_raise('edit failed')

    expect { run_edit('apply=1') }.to raise_error('edit failed')
    expect(Dir.children(@dir)).to be_empty
  end

  it 'previews generation without retaining the file or editing the post' do
    expect(manager).not_to receive(:edit_generated_message)

    run_edit

    expect(output.string).to include('generated type=document')
    expect(Dir.children(@dir)).to be_empty
  end

  it 'uses the local bot runtime directory for default scratch storage' do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('RUNTIME_DIRECTORY').and_return(@dir)
    runtime = File.join(@dir, 'edit_posts')
    expect(manager).to receive(:edit_generated_message) do |file_path:, **|
      expect(File.dirname(file_path)).to start_with("#{runtime}/")
    end

    run_edit('apply=1', tmpdir: nil)

    expect(Dir.children(runtime)).to be_empty
  end
end
