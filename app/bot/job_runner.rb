module Bot
  class JobRunner
    CANCEL_POLL_INTERVAL = 0.25
    CANCEL_GRACE_SECONDS = 5
    STOP_GRACE           = Integer(ENV.fetch('WORKER_STOP_GRACE', 45))

    def initialize(cancelled:, interrupted:, finished:)
      @cancelled   = cancelled
      @interrupted = interrupted
      @finished    = finished
    end

    def run(job_id, fork: false, &work)
      fork ? spawn_fork(job_id, &work) : spawn_thread(job_id, &work)
    ensure
      @finished.call(job_id) if job_id
    end

    private

    def spawn_thread(job_id, &work)
      thread = Thread.new do
        JobRestarted.reset!
        work.call
      rescue JobCancelled, JobRestarted
        nil
      rescue => e
        STDERR.puts "Error processing job: #{e.class}: #{e.message}"
        STDERR.puts e.backtrace.join("\n")
      end
      monitor_thread(thread, job_id)
    end

    def monitor_thread(thread, job_id)
      until thread.join(CANCEL_POLL_INTERVAL)
        action = interruption(job_id)
        if action == :restart
          stop(thread)
        elsif action == :cancel || cancelled?(job_id)
          thread.raise(JobCancelled)
          thread.join
          break
        end
      end
    end

    # Asks the job to stop at its next checkpoint (JobRestarted.check!), where its files are whole. Only a job that reaches none
    # in STOP_GRACE has the stop thrown into it, wherever it is.
    def stop(thread)
      JobRestarted.request!
      @stop_asked_at ||= monotonic_time
      return if @stop_thrown || monotonic_time - @stop_asked_at < STOP_GRACE

      @stop_thrown = true
      thread.raise(JobRestarted)
    end

    def spawn_fork(job_id, &work)
      pid = Kernel.fork do
        Process.setpgrp
        thread = Thread.current
        Signal.trap(:TERM) { thread.raise JobCancelled }
        Signal.trap(:USR1) { thread.raise JobRestarted }
        work.call
      rescue JobCancelled, JobRestarted
        exit! 0
      rescue => e
        STDERR.puts "Error processing job: #{e.class}: #{e.message}"
        STDERR.puts e.backtrace.join("\n")
        exit! 1
      end
      establish_process_group(pid)
      monitor(pid, job_id)
    end

    def monitor(pid, job_id)
      cancel_started_at = nil
      leader_reaped     = false

      loop do
        leader_reaped ||= !!Process.waitpid(pid, Process::WNOHANG)
        break if leader_reaped && !cancel_started_at

        if cancel_started_at
          break if leader_reaped && !process_group_alive?(pid)

          if monotonic_time - cancel_started_at >= CANCEL_GRACE_SECONDS
            signal(pid, :KILL)
            Process.waitpid(pid) unless leader_reaped
            break
          end
        elsif (signal_name = interruption_signal(job_id))
          cancel_started_at = monotonic_time if signal(pid, signal_name)
        elsif cancelled?(job_id)
          cancel_started_at = monotonic_time if signal(pid, :TERM)
        end

        sleep CANCEL_POLL_INTERVAL
      end
    rescue Errno::ECHILD
      nil
    end

    def cancelled?(job_id)
      @cancelled.call(job_id)
    rescue StandardError
      false
    end

    def interruption_signal(job_id)
      case interruption(job_id)
      when :restart then :USR1
      when :cancel  then :TERM
      end
    end

    def interruption(job_id)
      @interrupted.call(job_id)
    rescue StandardError
      nil
    end

    def signal(pid, signal)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH
      false
    end

    def process_group_alive?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH
      false
    end

    def establish_process_group(pid)
      Process.setpgid(pid, pid)
    rescue Errno::EACCES, Errno::ESRCH
      nil
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
