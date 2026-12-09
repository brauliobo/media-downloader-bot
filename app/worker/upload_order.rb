class Worker
  class UploadOrder
    def initialize(size)
      @pending = size.times.to_a
      @mutex   = Mutex.new
      @changed = ConditionVariable.new
    end

    def wait(position)
      @mutex.synchronize do
        @changed.wait(@mutex) until @pending.empty? || @pending.first == position
        @pending.first == position
      end
    end

    def release(position) = update { @pending.delete(position) }

    def cancel = update { @pending.clear }

    private

    def update
      @mutex.synchronize do
        yield
        @changed.broadcast
      end
    end
  end
end
