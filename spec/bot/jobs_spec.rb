require 'rails_helper'

RSpec.describe Bot::Jobs do
  before { BotJob.dataset.delete }

  let(:msg) do
    SymMash.new(from: {id: 123}, chat: {id: 123}, text: 'https://example.com', bot: Object.new, resp: {id: 1})
  end

  it 'queues a serializable job envelope and tracks its lifecycle' do
    jobs = described_class.new
    job  = jobs.submit(msg)

    expect(job).to include(id: be_a(String), owner_id: 123, chat_id: 123, message: include(text: 'https://example.com'))
    expect(job[:message]).not_to include(:bot, :resp)
    expect(jobs.size).to eq(1)
    expect(jobs.dequeue(worker: 'w1')).to eq(job)
    expect(jobs.size).to eq(0)
    expect(jobs.cancelled?(job[:id])).to be(false)
    expect(jobs.finish(job[:id])).to be(true)
    expect(jobs.cancel(job[:id], user_id: 123, chat_id: 123)).to eq(:not_found)
  end

  it 'marks the progress of a job each time its status is edited' do
    jobs  = described_class.new
    reply = SymMash.new(from: {id: 123}, chat: {id: 123}, message_id: 7, text: 'url')
    jobs.submit(reply)
    BotJob.dataset.update(updated_at: Time.now - 3600)

    jobs.touch(reply)

    expect(BotJob.first.updated_at).to be > Time.now - 60
  end

  it 'queues a message once while it is active' do
    jobs  = described_class.new
    reply = SymMash.new(from: {id: 123}, chat: {id: 123}, message_id: 7, text: 'url')
    job   = jobs.submit(reply)

    expect(jobs.submit(reply)).to eq(job)
    expect(jobs.size).to eq(1)
    expect(jobs.job_for('123:7')).to eq(job)
    jobs.finish(job[:id])
    expect(jobs.submit(reply)[:id]).not_to eq(job[:id])
  end

  it 'keeps the queues of the bots apart' do
    job = described_class.new(queue: 'tdbot').submit(msg)

    expect(described_class.new(queue: 'tgbot').dequeue(worker: 'w1')).to be_nil
    expect(described_class.new(queue: 'tdbot').dequeue(worker: 'w1')).to eq(job)
  end

  it 'registers inline jobs without adding them to the external queue' do
    jobs = described_class.new
    job  = jobs.register(msg)

    expect(jobs.size).to eq(0)
    expect(jobs.cancel(job[:id], user_id: 123, chat_id: 123)).to eq(:cancelled)
  end

  it 'is active from registration until finished' do
    jobs = described_class.new
    job  = jobs.register(msg)

    expect(jobs.active?(job[:id])).to be(true)
    jobs.finish(job[:id])
    expect(jobs.active?(job[:id])).to be(false)
  end

  it 'only lets the owner or an admin cancel a job' do
    jobs = described_class.new
    job  = jobs.submit(msg)

    expect(jobs.cancel(job[:id], user_id: 456, chat_id: 123)).to eq(:forbidden)
    expect(jobs.cancel(job[:id], user_id: 123, chat_id: 456)).to eq(:forbidden)
    expect(jobs.cancel(job[:id], user_id: 456, chat_id: 456, admin: true)).to eq(:cancelled)
    expect(jobs.cancel(job[:id], user_id: 123, chat_id: 123)).to eq(:already_cancelled)
    expect(jobs.cancelled?(job[:id])).to be(true)
  end

  it 'cancels all active jobs belonging to an owner in a chat' do
    jobs       = described_class.new
    first      = jobs.submit(msg)
    second     = jobs.submit(msg)
    other_chat = jobs.submit(SymMash.new(from: {id: 123}, chat: {id: 456}, text: 'url'))
    other_user = jobs.submit(SymMash.new(from: {id: 456}, chat: {id: 123}, text: 'url'))
    jobs.cancel(first[:id], user_id: 123, chat_id: 123)

    expect(jobs.cancel_all(user_id: 123, chat_id: 123)).to eq(1)
    expect(jobs.cancelled?(first[:id])).to be(true)
    expect(jobs.cancelled?(second[:id])).to be(true)
    expect(jobs.cancelled?(other_chat[:id])).to be(false)
    expect(jobs.cancelled?(other_user[:id])).to be(false)
    expect(jobs.cancel_all(user_id: 123, chat_id: 123)).to eq(0)
  end

  it 'lets an admin cancel active jobs across chats and owners' do
    jobs   = described_class.new
    first  = jobs.submit(msg)
    second = jobs.submit(SymMash.new(from: {id: 456}, chat: {id: 789}, text: 'url'))

    expect(jobs.cancel_all(user_id: 999, chat_id: 999, admin: true)).to eq(2)
    expect(jobs.cancelled?(first[:id])).to be(true)
    expect(jobs.cancelled?(second[:id])).to be(true)
  end

  it 'encodes and decodes compact cancel callback data' do
    data = described_class.cancel_data('job-id')

    expect(data).to eq('job:cancel:job-id')
    expect(described_class.cancel_id(data)).to eq('job-id')
    expect(described_class.cancel_id('unrelated')).to be_nil
  end

  it 'recognizes stop commands without matching longer command names' do
    expect(described_class.stop_command?('/stop')).to be(true)
    expect(described_class.stop_command?('/stop@media_bot')).to be(true)
    expect(described_class.stop_command?('/stop now')).to be(true)
    expect(described_class.stop_command?('/stopping')).to be(false)
  end
end

RSpec.describe Manager, '#enqueue_message' do
  before { BotJob.dataset.delete }

  around do |example|
    original = ENV['WITH_WORKER']
    ENV['WITH_WORKER'] = '1'
    example.run
  ensure
    ENV['WITH_WORKER'] = original
  end

  it 'registers inline jobs so /stop can cancel them' do
    manager = described_class.new
    bot     = double
    msg     = SymMash.new(from: {id: 123}, chat: {id: 456}, text: 'url')
    runner  = double
    manager.instance_variable_set(:@bot, bot)

    allow(bot).to receive(:fork_workers?).and_return(true)
    allow(Bot::JobRunner).to receive(:new) do |cancelled:, interrupted:, finished:|
      allow(runner).to receive(:run) do |id, fork: false, &_|
        expect(fork).to eq(true)
        expect(manager.jobs.cancel(id, user_id: 123, chat_id: 456)).to eq(:cancelled)
        expect(cancelled.call(id)).to be(true)
        expect(interrupted.call(id)).to be_nil
        finished.call(id)
      end
      runner
    end

    manager.enqueue_message(msg)

    expect(manager.queue_size).to eq(0)
    expect(runner).to have_received(:run).with(kind_of(String), fork: true)
  end

  it 'runs non-fork bots on a thread against the live bot so /stop can cancel them' do
    manager = described_class.new
    bot     = double(fork_workers?: false)
    msg     = SymMash.new(from: {id: 123}, chat: {id: 456}, text: 'url')
    worker  = double(process: true)
    runner  = double
    manager.instance_variable_set(:@bot, bot)

    allow(Bot::JobRunner).to receive(:new) do |finished:, **|
      allow(runner).to receive(:run) do |id, fork: false, &work|
        expect(fork).to eq(false)
        work.call
        finished.call(id)
      end
      runner
    end
    expect(Worker).to receive(:new).with(msg, service: bot, job_id: kind_of(String), resumable: false).and_return(worker)

    manager.enqueue_message(msg)

    expect(worker).to have_received(:process)
    expect(runner).to have_received(:run).with(kind_of(String), fork: false)
  end
end

RSpec.describe Manager, '#enqueue_message queueing' do
  let(:manager) { described_class.new }
  let(:bot)     { double(send_message: SymMash.new(message_id: 99)) }

  def message(id) = SymMash.new(from: {id: 123}, chat: {id: 456}, message_id: id, text: 'url')

  before do
    BotJob.dataset.delete
    manager.instance_variable_set(:@bot, bot)
  end

  it 'answers Queued at once to a message behind the same user\'s job, and keeps that reply for the worker' do
    manager.enqueue_message(message(1))
    expect(bot).not_to have_received(:send_message)

    job = manager.enqueue_message(message(2))

    expect(bot).to have_received(:send_message).once
    expect(manager.jobs.job_for(Bot::Jobs.key_of(message(2))).dig(:message, :resp, :message_id)).to eq(99)
    expect(job[:id]).not_to eq(manager.jobs.job_for(Bot::Jobs.key_of(message(1)))[:id])
  end

  it 'does not announce a message of another user' do
    manager.enqueue_message(message(1))
    manager.enqueue_message(SymMash.new(**message(2), from: {id: 321}))

    expect(bot).not_to have_received(:send_message)
  end
end

RSpec.describe Manager, '#cancel_job' do
  let(:msg) { SymMash.new(from: {id: 123}, chat: {id: 123}, text: 'https://example.com') }

  it 'delegates an authorized callback to the job coordinator' do
    manager  = described_class.new
    bot      = double
    job      = manager.jobs.submit(msg)
    callback = Bot::Callback.new(id: 'query', user_id: 123, chat_id: 123, data: Bot::Jobs.cancel_data(job[:id]))
    manager.instance_variable_set(:@bot, bot)

    expect(bot).to receive(:answer_callback).with(callback, text: 'Cancelling...')

    manager.cancel_job(callback)

    expect(manager.jobs.cancelled?(job[:id])).to be(true)
  end

  it 'rejects a callback from another user' do
    manager  = described_class.new
    bot      = double
    job      = manager.jobs.submit(msg)
    callback = Bot::Callback.new(id: 'query', user_id: 456, chat_id: 123, data: Bot::Jobs.cancel_data(job[:id]))
    manager.instance_variable_set(:@bot, bot)

    expect(bot).to receive(:answer_callback).with(callback, text: 'This job belongs to another user')

    manager.cancel_job(callback)

    expect(manager.jobs.cancelled?(job[:id])).to be(false)
  end

  it 'rejects the owner callback from another chat' do
    manager  = described_class.new
    bot      = double
    job      = manager.jobs.submit(msg)
    callback = Bot::Callback.new(id: 'query', user_id: 123, chat_id: 456, data: Bot::Jobs.cancel_data(job[:id]))
    manager.instance_variable_set(:@bot, bot)

    expect(bot).to receive(:answer_callback).with(callback, text: 'This job belongs to another user')

    manager.cancel_job(callback)

    expect(manager.jobs.cancelled?(job[:id])).to be(false)
  end
end

RSpec.describe Manager, '#bot_service_uri' do
  around do |example|
    http = ENV['BOT_HTTP']
    drb  = ENV['BOT_DRB']
    example.run
  ensure
    http.nil? ? ENV.delete('BOT_HTTP') : ENV['BOT_HTTP'] = http
    drb.nil?  ? ENV.delete('BOT_DRB')  : ENV['BOT_DRB'] = drb
  end

  it 'prefers DRb over HTTP for inline workers' do
    ENV['BOT_HTTP'] = 'http://127.0.0.1:1181'
    ENV['BOT_DRB']  = 'druby://127.0.0.1:1188'

    expect(described_class.new.bot_service_uri).to eq('druby://127.0.0.1:1188')
  end
end
