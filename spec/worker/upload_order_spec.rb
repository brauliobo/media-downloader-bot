require 'rails_helper'

RSpec.describe Worker::UploadOrder do
  let(:order) { described_class.new(2) }
  let(:release_first) { Queue.new }
  let(:waiting) { Queue.new }
  let(:outcomes) { Queue.new }

  before do
    executor  = Concurrent::FixedThreadPool.new(2)
    submitted = 0
    allow(Concurrent::FixedThreadPool).to receive(:new).with(2).and_return(executor)
    allow(executor).to receive(:post).and_wrap_original do |post, &task|
      pos = submitted
      submitted += 1
      post.call do
        release_first.pop if pos.zero?
        task.call
      end
    end
    allow(order).to receive(:wait).and_wrap_original do |wait, pos|
      waiting << pos
      wait.call(pos)
    end
  end

  after do
    order.cancel
    release_first << true
    @job&.join(5)
    Bot::JobRestarted.reset!
  end

  def ordered_job
    @job = Thread.new do
      [0, 1].api_peach(threads: 2, on_interrupt: order.method(:cancel)) do |pos|
        outcomes << [pos, order.wait(pos)]
      rescue Bot::JobCancelled
        outcomes << [pos, :cancelled]
        raise
      ensure
        order.release(pos)
      end
    rescue Bot::JobCancelled, Bot::JobRestarted => interruption
      outcomes << interruption.class
    end
    Timeout.timeout(5) { expect(waiting.pop).to eq(1) }
    @job
  end

  it 'gives the earlier input the first upload turn' do
    ordered_job
    expect(outcomes).to be_empty

    release_first << true

    Timeout.timeout(5) { expect([outcomes.pop, outcomes.pop]).to eq([[0, true], [1, true]]) }
  end

  it 'lets an already waiting input leave when the job is cancelled' do
    ordered_job.raise(Bot::JobCancelled)

    Timeout.timeout(5) do
      expect(outcomes.pop).to eq([1, :cancelled])
      release_first << true
      expect(outcomes.pop).to eq(Bot::JobCancelled)
    end
  end

  it 'lets an already waiting input leave when its predecessor is skipped on restart' do
    ordered_job
    Bot::JobRestarted.request!
    release_first << true

    Timeout.timeout(5) { expect([outcomes.pop, outcomes.pop]).to eq([[1, false], Bot::JobRestarted]) }
  end
end
