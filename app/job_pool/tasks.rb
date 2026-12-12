class JobPool
  class Tasks
    def initialize(size)
      @pool   = Concurrent::FixedThreadPool.new(size)
      @mutex  = Mutex.new
      @active = Set.new
    end

    delegate :shutdown, :shutdown?, :wait_for_termination, to: :@pool

    def post(&task)
      @pool.post { run(task) }
    end

    def stop
      @mutex.synchronize { @stopped = true }
    end

    def cancel
      @mutex.synchronize do
        @stopped = true
        @active.each { |thread| thread.raise(Bot::JobCancelled) }
      end
    end

    private

    def run(task)
      Thread.handle_interrupt(Bot::JobCancelled => :never) do
        return unless @mutex.synchronize { @active.add(Thread.current) unless @stopped }

        begin
          Thread.handle_interrupt(Bot::JobCancelled => :immediate) { task.call }
        ensure
          @mutex.synchronize { @active.delete(Thread.current) }
        end
      end
    rescue Bot::JobCancelled
      raise unless @stopped
    end
  end
end
