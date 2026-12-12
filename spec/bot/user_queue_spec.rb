require 'rails_helper'

RSpec.describe Bot::UserQueue do
  before { described_class.instance_variable_set(:@instance, nil) }

  let(:bot)          { Bot::Mock.new }
  let(:admin_id)     { Bot::MsgHelpers::ADMIN_CHAT_ID }
  let(:non_admin_id) { 424242 }

  def msg_for(user_id)
    SymMash.new from: { id: user_id }, chat: { id: user_id }, text: ''
  end

  describe '#with_user_slot' do
    it 'runs stop commands without waiting for an occupied user slot' do
      queue = described_class.instance
      queue.acquire(non_admin_id)
      ran = false
      msg = msg_for(non_admin_id)
      msg.text = '/stop'

      queue.with_user_slot(bot, msg) { ran = true }

      expect(ran).to be(true)
    ensure
      queue&.release(non_admin_id)
    end

    it 'serializes concurrent jobs from the same non-admin user' do
      queue   = described_class.instance
      started = Queue.new
      gate    = Queue.new
      order   = []

      threads = 3.times.map do |i|
        Thread.new do
          queue.with_user_slot(bot, msg_for(non_admin_id)) do
            started << i
            gate.pop
            order << i
          end
        end
      end

      expect(started.pop).to eq(0)
      sleep 0.1
      expect(started.size).to eq(0)

      gate << :go; expect(started.pop).to eq(1)
      sleep 0.1
      expect(started.size).to eq(0)

      gate << :go; expect(started.pop).to eq(2)
      gate << :go

      threads.each(&:join)
      expect(order).to eq([0, 1, 2])
    end

    it 'lets admins run jobs concurrently' do
      queue = described_class.instance
      peak  = 0
      pmtx  = Mutex.new
      gate  = Queue.new
      n     = 0
      nmtx  = Mutex.new

      threads = 3.times.map do
        Thread.new do
          queue.with_user_slot(bot, msg_for(admin_id)) do
            cur = nmtx.synchronize { n += 1 }
            pmtx.synchronize { peak = cur if cur > peak }
            gate.pop
          end
        end
      end

      sleep 0.2
      3.times { gate << :go }
      threads.each(&:join)
      expect(peak).to eq(3)
    end

    [true, false].each do |inline|
      it "announces a wait only for inline work (inline=#{inline})" do
        previous = ENV['WITH_WORKER']
        ENV['WITH_WORKER'] = inline ? '1' : nil
        queue = described_class.instance
        msg   = msg_for(non_admin_id)
        queue.acquire(non_admin_id)
        allow(bot).to receive(:send_message).and_return(SymMash.new(message_id: 99))
        allow(queue).to receive(:acquire).and_wrap_original do |acquire, user_id|
          queue.release(user_id)
          acquire.call(user_id)
        end

        queue.with_user_slot(bot, msg) { expect(msg.resp&.message_id).to eq(inline ? 99 : nil) }

        if inline
          expect(bot).to have_received(:send_message).with(msg, described_class::QUEUED_MSG).once
        else
          expect(bot).not_to have_received(:send_message)
        end
      ensure
        ENV['WITH_WORKER'] = previous
      end
    end

    it 'releases the slot when the block raises' do
      queue = described_class.instance
      expect { queue.with_user_slot(bot, msg_for(non_admin_id)) { raise 'boom' } }.to raise_error('boom')
      expect(queue.queued?(non_admin_id)).to be false
    end

  end
end
