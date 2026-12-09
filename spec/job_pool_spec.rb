require 'rails_helper'

RSpec.describe JobPool do
  it 'drains work already running when its waiting caller is cancelled' do
    events   = Queue.new
    started  = Queue.new
    release  = Queue.new
    finished = []
    executor = Concurrent::FixedThreadPool.new(1)
    allow(Concurrent::FixedThreadPool).to receive(:new).with(1).and_return(executor)
    allow(executor).to receive(:wait_for_termination).and_wrap_original do |wait, *args|
      events << :waiting
      wait.call(*args)
    end

    worker = Thread.new do
      described_class.new(jobs: 1).each(%i[active queued]) do |item|
        started << item
        release.pop
        finished << item
      end
    rescue Bot::JobCancelled
      events << :cancelled
    end

    Timeout.timeout(5) do
      expect(started.pop).to eq(:active)
      expect(events.pop).to eq(:waiting)
      worker.raise(Bot::JobCancelled)
      expect(events.pop).to eq(:waiting)
      release << true
      expect(events.pop).to eq(:cancelled)
      expect(finished).to eq([:active])
    end
  ensure
    2.times { release << true }
    worker&.join(5)
    executor.wait_for_termination(5)
  end

  it 'returns before work finishes when waiting is disabled' do
    release  = Queue.new
    finished = Queue.new
    pool     = described_class.new(jobs: 1)

    Timeout.timeout(5) do
      result = pool.each([:item], wait: false) { |item| release.pop; finished << item }

      expect(result).to be(pool)
      expect(finished).to be_empty
      release << true
      expect(finished.pop).to eq(:item)
    end
  ensure
    release << true
  end

  it 'propagates a restart raised by a task without a global restart request' do
    expect do
      described_class.new(jobs: 1).each([:upload]) { raise Bot::JobRestarted, 'upload must resume' }
    end.to raise_error(Bot::JobRestarted, 'upload must resume')
  end

  it 'streams parallel results in input order' do
    completed = Queue.new
    values = described_class.new(jobs: 3).ordered_map([0.06, 0.03, 0.01]) do |delay|
      sleep delay
      completed << delay
      delay
    end.to_a

    expect(values).to eq([0.06, 0.03, 0.01])
    expect(completed.pop).to eq(0.01)
  end

  it 'raises worker errors to the ordered consumer' do
    results = described_class.new(jobs: 2).ordered_map([1, 2, 3]) do |value|
      raise 'worker failed' if value == 2

      value
    end

    expect { results.to_a }.to raise_error('worker failed')
  end

  it 'lets running tasks finish instead of killing them when another one fails' do
    finished = Queue.new
    results = described_class.new(jobs: 2).ordered_map([:slow, :failing]) do |item|
      raise 'worker failed' if item == :failing

      sleep 0.1
      finished << item
    end

    expect { results.to_a }.to raise_error('worker failed')
    expect(finished.size).to eq(1)
  end

  it 'identifies failed ordered tasks without exposing worker coordination' do
    error = nil
    begin
      described_class.new(jobs: 2).ordered_each(%w[first second], perform: lambda { |item|
        raise 'worker failed' if item == 'second'

        item.upcase
      }) { |_item, _value, _index| }
    rescue described_class::TaskError => e
      error = e
    end

    expect(error.item).to eq('second')
    expect(error.index).to eq(1)
    expect(error.original.message).to eq('worker failed')
  end
end
