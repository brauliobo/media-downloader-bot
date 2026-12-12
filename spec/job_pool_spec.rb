require 'rails_helper'

RSpec.describe JobPool do
  %i[each ordered_map].each do |method|
    it "interrupts active #{method} tasks, waits for cleanup and skips queued work on cancellation" do
      events  = Queue.new
      release = Queue.new
      worker  = Thread.new do
        result = described_class.new(jobs: 1).public_send(method, %i[active queued]) do |item|
          events << item
          release.pop
          events << :uploaded
        ensure
          events << :cleanup
          release.pop
        end
        result.to_a if method == :ordered_map
      rescue Bot::JobCancelled
        events << :cancelled
      end

      Timeout.timeout(5) do
        expect(events.pop).to eq(:active)
        worker.raise(Bot::JobCancelled)
        expect(events.pop).to eq(:cleanup)
        expect(events).to be_empty
        release << true
        expect(events.pop).to eq(:cancelled)
      end
    ensure
      release.close
      worker&.join(5)
    end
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
