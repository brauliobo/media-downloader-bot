require 'rails_helper'
require 'tmpdir'
require_relative '../support/replaying_manager'

RSpec.describe Replay::Handler do
  let(:dir)       { Dir.mktmpdir }
  let(:legacy)    { Replay::Log.new(path: File.join(dir, 'replayed.jsonl')) }
  let(:forwarded) { Forwarding::Log.new(path: File.join(dir, 'forwarded.jsonl')) }
  let(:manager)   { ReplayingManager.new }
  let(:engine)    { Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01) }

  before { [1, 2, 3].each { |id| forwarded.record({ chat_id: -100 }, { chat_id: -200 }, id, 10 + id) } }

  after do
    Job.dataset.delete
    FileUtils.remove_entry(dir)
  end

  def run(**params) = engine.start(kind: 'replay', params: { chat_id: -200, **params }, parallel: 3)[:id].then { |id| settled(id) }

  def settled(id) = Timeout.timeout(5) { sleep 0.01 until Job[id].state.in?(%w[completed failed stopped]) }.then { Job[id] }

  it 'replays the messages forwarded into the chat and tracks every message the bot sent, with its hashtags' do
    job = run

    expect(job).to have_attributes(state: 'completed', parallel: 3)
    expect(job.counts).to eq('done' => 3)
    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12, 13)
    item = JobItem.first(key: '-200:11')
    expect(item.outcome).to include(hashtags: '#Livro #Yoga', options: '', input: { type: 'document', file_name: 'Book 11.pdf', size: 10, inputs: [{ opts: { lang: 'pt' } }] })
    expect(item.messages.first).to have_attributes(chat_id: -200, kind: 'Audio', failed: false, hashtags: '#Livro #Yoga', link: "https://t.me/c/200/#{item.messages.first.message_id}")
  end

  it 'does not convert again the file of another message (another topic) of the same chat: the duplicate is answered with the link of the book' do
    manager = ReplayingManager.new(same_file: [11, 13])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 }, parallel: 1)[:id]
    settled(id)

    original = JobItem.first(key: '-200:11')
    book     = original.messages.first
    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12)
    expect(JobItem.first(key: '-200:13')).to have_attributes(status: 'done', checksum: 'sum-11').and(have_attributes(messages: []))
    expect(JobItem.first(key: '-200:13').outcome).to include(duplicate_of: '-200:11', link: book.link)
    expect(original.checksum).to eq('sum-11')
    expect(manager.replies).to eq([{ chat_id: -200, message_id: 13, text: "Already converted: #{book.link}" }])
  end

  it 'tells the duplicate of a book still being converted where it is, by the link of its message' do
    manager = ReplayingManager.new(same_file: [11, 13])
    handler = described_class.new(manager, forwarded: forwarded, replayed: legacy)
    job     = Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 })
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:11', status: 'running', checksum: 'sum-11', result: Sequel.pg_jsonb(input: { file_name: 'Book 11.pdf', size: 10 }))
    twin = JobItem.create(job_id: job.id, kind: 'replay', key: '-200:13', status: 'running', result: Sequel.pg_jsonb(input: { file_name: 'Book 11.pdf', size: 10 }))

    expect(handler.perform(job, twin)).to include(duplicate_of: '-200:11', messages: [])
    expect(manager.replies.map { |reply| reply[:text] }).to eq(['Already being converted: https://t.me/c/200/11'])
    expect(manager.replayed).to be_empty
  end

  it 'converts a file again when the earlier one failed, and one with the same name and size but another content' do
    manager = ReplayingManager.new(same_file: [11, 13])
    handler = described_class.new(manager, forwarded: forwarded, replayed: legacy)
    job     = Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 })
    input   = Sequel.pg_jsonb(input: { file_name: 'Book 11.pdf', size: 10 })
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:11', status: 'failed', checksum: 'sum-11', result: input)
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:12', status: 'done', checksum: 'other', result: input)
    twin = JobItem.create(job_id: job.id, kind: 'replay', key: '-200:13', status: 'running', result: input)

    expect(handler.perform(job, twin)).not_to include(:duplicate_of)
    expect(manager.replayed.map { |m| m[:id] }).to eq([13])
  end

  describe 'a message joining the queue' do
    let(:manager) { ReplayingManager.new(same_file: [11, 13]) }
    let(:handler) { described_class.new(manager, forwarded: forwarded, replayed: legacy) }
    let(:job)     { Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 }) }
    let(:input)   { Sequel.pg_jsonb(input: { file_name: 'Book 11.pdf', size: 10 }) }

    def item(id, **attrs) = JobItem.create(job_id: job.id, kind: 'replay', key: "-200:#{id}", result: input, **attrs)

    it 'gets the standard Queued reply' do
      expect(handler.queued(item(13))).to be_nil
      expect(manager.announced).to eq([13])
      expect(manager.replies).to be_empty
    end

    it 'keeps the Queued reply while it waits' do
      handler.queued(item(13))

      expect(manager.deleted).to be_empty
    end

    it 'deletes the Queued reply it sent when a slot took the message while it was being sent' do
      manager = ReplayingManager.new(while_sending: -> { JobItem.first(key: '-200:13').update(status: 'running') })
      handler = described_class.new(manager, forwarded: forwarded, replayed: legacy)

      expect(handler.queued(item(13))).to be_nil
      expect(manager.announced).to eq([13])
      expect(manager.deleted).to eq([ReplayingManager::SENT_ID])
    end

    it 'gets no Queued reply when a slot took it meanwhile, the worker posts its own status' do
      expect(handler.queued(item(13, status: 'running'))).to be_nil
      expect(manager.announced).to be_empty
    end

    it 'leaves the link of the book to the run when a slot took it meanwhile' do
      item(11, status: 'done', checksum: 'sum-11')

      expect(handler.queued(item(13, status: 'running'))).to be_nil
      expect(manager.replies).to be_empty
    end

    it 'is settled with the link of the book, not queued, when the group has the file already' do
      item(11, status: 'done', checksum: 'sum-11')

      expect(handler.queued(item(13))).to include(duplicate_of: '-200:11', messages: [])
      expect(manager.announced).to be_empty
      expect(manager.replies.map { |reply| reply[:message_id] }).to eq([13])
    end
  end

  it 'deletes the Queued reply when the message starts, the worker posts its own status' do
    queued  = { id: 500, chat_id: -200, type: 'Text', text: Bot::UserQueue::QUEUED_MSG, reply_to_message_id: 11 }
    manager = ReplayingManager.new(messages: [queued])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    settled(id)

    expect(manager.deleted).to eq([500])
  end

  it 'imports the legacy log: the books the bot answered are done and tracked, not replayed again' do
    legacy.record(-200, 11)
    manager.messages << { id: 500, chat_id: -200, type: 'Audio', text: "Book\n#Old", reply_to_message_id: 11 }

    run

    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(12, 13)
    expect(JobItem.done.count).to eq(3)
    expect(JobItem.first(key: '-200:11')).to have_attributes(attempts: 0)
    expect(JobItem.first(key: '-200:11').messages.map(&:message_id)).to eq([500])
    expect(JobItem.first(key: '-200:11').outcome).to include(hashtags: '#Old')
  end

  it 'replays again the legacy books the bot never answered, because the process died with them' do
    legacy.record(-200, 11)

    run

    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12, 13)
  end

  it 'fails the book the bot only answered with an error and retries it, deleting the error reply first' do
    manager = ReplayingManager.new(answers: { 12 => [{ type: 'Text', text: 'failed: EOFError' }] })
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'failed' }

    expect(JobItem.failed.first).to have_attributes(key: '-200:12', error: 'the bot only answered with an error')
    expect(JobMessage.failures.count).to eq(1)

    manager.instance_variable_set(:@answers, {})
    engine.retry_items(JobItem.failed.select_map(:id))
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }

    expect(manager.deleted).to eq(JobMessage.failures.select_map(:message_id))
    expect(JobMessage.failures.live.count).to eq(0)
    expect(JobItem.first(key: '-200:12')).to have_attributes(status: 'done', attempts: 2)
  end

  it 'finds the books the legacy log replayed but the bot only answered with an error and retries them when asked' do
    legacy.record(-200, 11)
    legacy.record(-200, 12)
    manager = ReplayingManager.new(messages: [{ id: 99, chat_id: -200, type: 'Text', text: 'failed: EOFError', reply_to_message_id: 12 },
                                              { id: 98, chat_id: -200, type: 'Audio', text: 'Book', reply_to_message_id: 11 }])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)

    id = engine.start(kind: 'replay', params: { chat_id: -200, retry_failed: '1' })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }

    expect(JobItem.done.count).to eq(3)
    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(12, 13)
    expect(manager.deleted).to eq([99])
  end

  it 'keeps the answers of a run that died after the bot answered, instead of converting the book twice' do
    answered = { id: 500, chat_id: -200, type: 'Audio', text: "Book\n#Old", reply_to_message_id: 11 }
    manager  = ReplayingManager.new(messages: [answered])
    engine   = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    job      = Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 })
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:11', status: 'running', attempts: 1)

    engine.recover!
    Timeout.timeout(5) { sleep 0.01 until Job[job.id].state == 'completed' }

    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(12, 13)
    expect(JobItem.first(key: '-200:11').outcome).to include(hashtags: '#Old')
  end

  it 'converts again the book a dead run left only a status line for, deleting the line' do
    status  = { id: 500, chat_id: -200, type: 'Text', text: 'Downloading...', reply_to_message_id: 11 }
    manager = ReplayingManager.new(messages: [status])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    job     = Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 })
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:11', status: 'running', attempts: 1)

    engine.recover!
    Timeout.timeout(5) { sleep 0.01 until Job[job.id].state == 'completed' }

    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12, 13)
    expect(manager.deleted).to eq([500])
    expect(JobItem.first(key: '-200:11')).to have_attributes(status: 'done')
  end

  it 'fails the book the bot answered with status lines only' do
    manager = ReplayingManager.new(answers: { 12 => [{ type: 'Text', text: 'Downloading...' }] })
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'failed' }

    expect(JobItem.first(key: '-200:12')).to have_attributes(status: 'failed', error: 'the bot sent no book')
    expect(JobItem.done.count).to eq(2)
  end

  it 'fails the book the bot never answered, as when its job vanished' do
    manager = ReplayingManager.new(answers: { 12 => [] })
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'failed' }

    expect(JobItem.first(key: '-200:12')).to have_attributes(status: 'failed', error: 'the bot sent no book')
  end

  it 'waits for the worker still converting a book after the bot restarted, instead of taking its status message for an answer' do
    status   = { id: 500, chat_id: -200, type: 'Text', text: 'Downloading...', reply_to_message_id: 11 }
    manager  = ReplayingManager.new(messages: [status], active: [11])
    engine   = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    job      = Job.create(kind: 'replay', state: 'running', parallel: 1, params: { chat_id: -200 })
    JobItem.create(job_id: job.id, kind: 'replay', key: '-200:11', status: 'running', attempts: 1)

    engine.recover!
    Timeout.timeout(5) { sleep 0.01 until Job[job.id].state == 'completed' }

    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12, 13)
    expect(JobItem.first(key: '-200:11').outcome).to include(hashtags: '#Livro #Yoga')
  end

  it 'changes the hashtags in the captions of the posted media' do
    run
    item = JobItem.first(key: '-200:11')
    engine.edit(item.id, hashtags: '#Novo')
    engine.apply(item.id)

    expect(manager.captions).to eq([{ chat_id: -200, message_id: item.messages.first.message_id, from: '#Livro #Yoga', to: '#Novo' }])
    expect(item.messages.first.reload.hashtags).to eq('#Novo')
    engine.apply(item.id)
    expect(manager.captions.size).to eq(1)
  end

  it 'stops tracking a message that is gone from the chat and still changes the hashtags of the others' do
    answers = { 11 => [{ type: 'Audio', text: "Book\n#Livro" }, { type: 'Document', text: "Book\n#Livro" }] }
    manager = ReplayingManager.new(answers: answers, gone: [1001])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }
    item = JobItem.first(key: '-200:11')

    engine.edit(item.id, hashtags: '#Novo')
    engine.apply(item.id)

    expect(manager.captions).to eq([{ chat_id: -200, message_id: 1002, from: '#Livro', to: '#Novo' }])
    expect(JobMessage.first(message_id: 1001).deleted_at).not_to be_nil
    expect(JobMessage.first(message_id: 1002)).to have_attributes(hashtags: '#Novo', deleted_at: nil)
  end

  describe 'a book posted without hashtags' do
    let(:yml) do
      File.join(dir, 'book.yml').tap do |path|
        page = { 'page' => { 'number' => 1, 'items' => [{ 'paragraph' => { 'sentences' => [{ 'text' => 'A filosofia hermética.' }] } }] } }
        File.write(path, { 'language' => 'pt', 'pages' => [page] }.to_yaml)
      end
    end
    let(:answers) { { 11 => [{ type: 'Document', text: 'Book' }, { type: 'Audio', text: 'Book' }] } }
    let(:manager) { ReplayingManager.new(answers: answers, files: { 1001 => { name: 'book.yml', path: yml } }) }

    before { allow(AI::Agy).to receive(:json_prompt).and_return(%w[Hermetismo Filosofia Universo].map { |tag| { 'tag' => tag } }) }

    it 'gets them again from the yml posted with it, in the captions of everything posted' do
      run
      item = JobItem.first(key: '-200:11')
      expect(item.outcome[:hashtags]).to eq('')

      engine.retag(item.id)

      tags = '#Hermetismo #Filosofia #Universo'
      expect(item.refresh.outcome[:hashtags]).to eq(tags)
      expect(manager.captions).to match_array([1001, 1002].map { |message_id| { chat_id: -200, message_id: message_id, from: '', to: tags } })
      expect(item.messages.map(&:hashtags)).to eq([tags, tags])
    end

    it 'says why it cannot when no yml was posted' do
      run
      item = JobItem.first(key: '-200:12')

      expect { engine.retag(item.id) }.to raise_error('no yml was posted with the book')
    end
  end

  it 'deletes the error replies a dead run left in the chat, tracked or not, before every run' do
    leftover = { id: 99, chat_id: -200, type: 'Text', text: 'Processing error: ArgumentError: boom', reply_to_message_id: 12 }
    refused  = { id: 98, chat_id: -200, type: 'Text', text: 'No URL or media provided', reply_to_message_id: 13 }
    manager  = ReplayingManager.new(messages: [leftover, refused])
    engine   = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)

    id = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }

    expect(manager.deleted).to contain_exactly(98, 99)
    expect(manager.replayed.map { |m| m[:id] }).to contain_exactly(11, 12, 13)
  end

  it 'deletes an error reply however far back in the chat it is' do
    old     = { id: 20, chat_id: -200, type: 'Text', text: 'Processing error: Faraday::TimeoutError', reply_to_message_id: 12 }
    newer   = (100...300).map { |id| { id: id, chat_id: -200, type: 'Text', text: "chat #{id}" } }
    manager = ReplayingManager.new(messages: [old, *newer])
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)

    id = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }

    expect(manager.deleted).to eq([20])
  end

  it 'keeps only the book of a run that left status lines behind, as a resumed one does' do
    manager = ReplayingManager.new(answers: { 12 => [{ type: 'Text', text: 'Processing page 1/9' }, { type: 'Audio', text: 'Book 12' }] })
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)

    id = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'completed' }

    expect(JobItem.first(key: '-200:12').messages.map(&:kind)).to eq(['Audio'])
    expect(manager.deleted.size).to eq(1)
  end

  it 'reprocesses a done book from scratch, deleting everything sent for it' do
    run
    item = JobItem.first(key: '-200:12')
    sent = item.messages.map(&:message_id)
    item.update(attempts: 3)

    expect(engine.retry_items([item.id], discard: true)).to eq(1)
    Timeout.timeout(5) { sleep 0.01 until item.reload.status == 'done' && item.messages_dataset.live.any? }

    expect(manager.deleted).to include(*sent)
    expect(manager.replayed.map { |m| m[:id] }.count(12)).to eq(2)
    expect(item).to have_attributes(attempts: 1)
    expect(engine.retry_items([item.id])).to eq(0)
  end

  it 'deletes a tracked message from the chat and remembers it' do
    run
    message = JobItem.first(key: '-200:13').messages.first

    expect(engine.delete_message(message.id)).to include(deleted_at: be_present)
    expect(manager.deleted).to eq([message.message_id])
    expect(JobMessage.live.count).to eq(2)
  end

  it 'deletes live failure messages immediately when retrying failed items of a job' do
    manager = ReplayingManager.new(answers: { 12 => [{ type: 'Text', text: 'failed: EOFError' }] })
    engine  = Tracked::Engine.new({ 'replay' => described_class.new(manager, forwarded: forwarded, replayed: legacy) }, tick: 0.01)
    id      = engine.start(kind: 'replay', params: { chat_id: -200 })[:id]
    Timeout.timeout(5) { sleep 0.01 until Job[id].state == 'failed' }

    failed_ids = JobMessage.failures.select_map(:message_id)
    expect(JobMessage.failures.live.count).to eq(1)

    engine.stop(id)
    manager.instance_variable_set(:@answers, {})
    expect(engine.retry_failed(id)).to eq(1)

    expect(manager.deleted).to eq(failed_ids)
    expect(JobMessage.failures.live.count).to eq(0)
  end
end
