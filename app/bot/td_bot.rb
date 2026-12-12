require 'tdlib-ruby'
require 'concurrent/map'
require 'set'

module Bot
  class TDBot < Base
    include TD::Logging
    include RateLimiter
    include AlbumSending

    self.max_caption = 4096
    MEDIA_SEND_TIMEOUT = 1_800
    TEXT_SEND_TIMEOUT = 120
    SEND_OUTCOME_LIMIT = 1_000
    SendOutcome = Struct.new(:message, :error, keyword_init: true) do
      def message_id = message&.id
    end

    class_attribute :td
    class_attribute :message_handler, :message_sender, :file_manager, :message_send_outcomes, :status_jobs
    TD::Client.configure_for_bot
    self.td = TD::Client.new timeout: nil
    self.message_handler = TD::MessageHandler.new(td)
    message_handler.singleton_class.prepend(::TDBot::MessageTopic)
    message_handler.singleton_class.prepend(::TDBot::MessageAttachments)
    self.message_sender  = ::TDBot::MessageSender.new(td)
    self.file_manager    = TD::FileManager.new(td)
    self.message_send_outcomes = Concurrent::Map.new
    self.status_jobs = Concurrent::Map.new
    record_send_outcome = lambda do |update, outcome|
      message_send_outcomes.delete(message_send_outcomes.keys.first) if message_send_outcomes.size >= SEND_OUTCOME_LIMIT
      message_send_outcomes[[update.message.chat_id, update.old_message_id]] = outcome
    end
    td.on TD::Types::Update::MessageSendSucceeded do |update|
      record_send_outcome.call(update, SendOutcome.new(message: update.message))
    end
    td.on TD::Types::Update::MessageSendFailed do |update|
      record_send_outcome.call(update, SendOutcome.new(error: TD::Error.new(update.error)))
    end
    td.setup_authentication_handlers

    def self.start(on_callback: nil, &block)
      ENV['CUDA'] = '1'
      Zipper.size_mb_limit = 2_000

      bot = self.new
      Thread.new{ td.connect }
      bot.listen(on_callback: on_callback) do |msg|
        Thread.new do
          Bot::UserQueue.instance.with_user_slot(bot, msg) { block.call msg }
        rescue => e
          STDERR.puts "td dispatch error: #{e.full_message}"
        end
      end
      bot
    end

    def listen(on_callback: nil, &handler)
      dlog "[LISTEN] waiting for messages..."
      message_handler.setup_handlers(&handler)
      setup_callback_handler(on_callback) if on_callback
      if ENV['TDLIB_PROCESS_UNREAD'].to_s == '1'
        Thread.new do
          dlog "[UNREAD_THREAD] starting wait for auth"
          if td.wait_for_ready(timeout: 600)
            message_handler.process_unread_messages
          else
            dlog "[UNREAD_THREAD] timeout waiting for auth"
          end
        end
      else
        dlog "[UNREAD_KICK] skipped (TDLIB_PROCESS_UNREAD!=1)"
      end
    end

    def download_file(file_id_or_info, priority: 32, offset: 0, limit: 0, synchronous: true, dir: nil, remote_id: Bot::FileId.remote(file_id_or_info))
      file_id_or_info = Bot::FileId.fetchable(td, remote_id) if remote_id
      result = file_manager.download_file(
        file_id_or_info, priority: priority, offset: offset, limit: limit,
        synchronous: synchronous, dir: dir
      )
      raise "Failed to download file: #{result[:error]}" if result[:error]

      result[:local_path].presence or raise "Failed to download file: no local path available (got: #{result.inspect})"
    end

    def normalize_params(params, type:)
      p = params.dup
      if type.to_sym == :paid_media
        media      = p.delete(:media).first
        media_type = media[:type].to_sym
        p[:file]      = p.delete(:file_path)
        p[media_type] = media[:media_path]
        p[:thumb]     = media.values_at(:thumbnail_path, :thumb_path, :thumbnail, :thumb).compact.first
        p.merge!(media.slice(:duration, :width, :height, :title, :performer, :supports_streaming).compact)
      else
        media_type = type.to_sym
        p[media_type] = p.delete(:file_path)
        p.delete(:file_mime)
        p[:thumb] = p.delete(:thumb_path) || p.delete(:thumbnail_path) || p.delete(:thumbnail)
      end
      [media_type, p]
    end

    def send_message(msg, text, type: 'message', parse_mode: 'MarkdownV2', delete: nil, delete_both: nil, cancel_job: nil, **params)
      t = type.to_s
      media_type, params = normalize_params(params, type: type) unless t.in?(%w[message text])
      text = media_caption(msg, text, parse_mode) if media_type
      ret = with_rate_limit('send_message') do
        throttle!(msg.chat.id)
        reply_to = incoming_message_id(msg, :id, :message_id)
        dlog "[TD_SEND_MESSAGE] reply_to=#{reply_to} msg.class=#{msg.class}"
        if t.in? %w[message text]
          result = message_sender.send_text(
            msg.chat.id,
            text,
            parse_mode:   parse_mode,
            reply_to:     reply_to,
            reply_markup: job_reply_markup(cancel_job),
          )
          result = sent_id(result, chat_id: msg.chat.id)
        else
          result = send_media(msg.chat.id, media_type, text, reply_to: reply_to, **params)
        end
        finalize_sent_message(msg, SymMash.new(result), delete: delete, delete_both: delete_both)
      end
      ret ||= SymMash.new(message_id: 0, text: text)
      status_jobs[[msg.chat.id, ret.message_id]] = cancel_job if cancel_job && ret.message_id.to_i.positive?
      ret
    end

    # Buttons are unavailable on TD, so a "/stop" reply to a job's status message cancels only that job.
    # The reply targets the final message id, while the status was tracked under the id returned on send.
    def reply_job_id(msg)
      reply_id = msg.reply_to_message_id or return
      status_jobs.each_pair.find do |(chat_id, id), _|
        chat_id == msg.chat.id && [id, message_send_outcomes[[chat_id, id]]&.message_id].include?(reply_id)
      end&.last
    end

    def album_caption(msg, text, parse_mode) = media_caption(msg, text, parse_mode)

    def send_album_batch(msg, batch, parse_mode)
      chat_id  = msg.chat.id
      messages = with_rate_limit('send_album') do
        throttle!(chat_id)
        message_sender.with_upload_files do |sender|
          queued = queue_album(sender, chat_id, batch, parse_mode) or next
          finish_media_messages(chat_id, queued)
        end
      end
      messages || send_album_items(msg, batch, parse_mode)
    end

    def media_caption(msg, text, parse_mode)
      Caption.prepare(text, parse_mode: parse_mode) { |full| send_message(msg, full, parse_mode: parse_mode) }
    end

    def send_album_items(msg, batch, parse_mode)
      batch.items.map do |up, caption|
        with_rate_limit('send_album_item') do
          throttle!(msg.chat.id)
          type = Utils::MimeTypes.telegram_type(up)
          type = :document unless type.in?(%i[video photo])
          params = { type => up.fn_out, reply_to: nil }
          params.merge!(parse_mode: parse_mode, timeout: MEDIA_SEND_TIMEOUT) if type == :photo
          send_media(msg.chat.id, type, caption, **params)
        end
      end
    end

    def edit_message(msg, id, text: nil, type: 'text', parse_mode: 'MarkdownV2', force: false, cancel_job: nil, **params)
      reply_markup = job_reply_markup(cancel_job)
      key = [msg.chat.id, id]
      status_jobs[key] = cancel_job if cancel_job
      status_jobs.delete(key) if cancel_job == false
      throttle_edit(msg.chat.id, id, force: force) do
        with_rate_limit('edit_message') do
          message_sender.edit_message(msg.chat.id, id, text, parse_mode: parse_mode, reply_markup: reply_markup)
          true
        end || false
      end
    end

    delegate :edit_generated_message, :upload_generated_media, :ensure_forum_topic, :find_chats,
             :resolve_chat_identifier, :chat_message, *CHAT_OPERATIONS, to: :post_editor

    def post_editor
      @post_editor ||= ::TDBot::PostEditor.new(self)
    end

    def perform_delete_message(msg, id)
      result = message_sender.delete_message_public(msg.chat.id, id)
      dlog "[TD_DELETE] result=#{result ? 'success' : 'failed'}"
      result
    end

    def answer_callback(callback, text: nil)
      td.answer_callback_query(
        callback_query_id: callback.id,
        text:              text.to_s,
        show_alert:        false,
        url:               '',
        cache_time:        0,
      ).value(15)
    rescue TD::Error
      nil
    end

    def edit(msg, text)
      edit_message(msg, msg.id, text: text)
    end

    def with_rate_limit(tag, &block)
      super
    rescue TD::Error => e
      STDERR.puts "[TD_ERROR] #{e.class}: #{e.message}"
      dlog "[TD_ERROR] #{e.class}: #{e.message}"
      raise
    rescue => e
      STDERR.puts "[TD_ERROR] #{e.class}: #{e.message}\n#{e.backtrace&.first(5)&.join("\n")}"
      dlog "[TD_ERROR] #{e.class}: #{e.message}"
      raise
    end

    private

    def send_media(chat_id, type, text, **params)
      message_sender.with_upload_files do |sender|
        result = sender.public_send("send_#{type}", chat_id, text, **params)
        wait_for_media_send(result, chat_id: chat_id, timeout: params[:timeout].to_i.nonzero? || MEDIA_SEND_TIMEOUT)
      end
    end

    def queue_album(sender, chat_id, batch, parse_mode)
      result = sender.send_media_album(chat_id, batch.uploads, caption: batch.caption, parse_mode: parse_mode, timeout: MEDIA_SEND_TIMEOUT)
      Array(result.try(:messages) || result) if result
    rescue TD::Error => e
      raise unless e.message.to_s.include?('InputFile is not specified')
    end

    def setup_callback_handler(handler)
      td.on TD::Types::Update::NewCallbackQuery do |query|
        next unless query.payload.is_a?(TD::Types::CallbackQueryPayload::Data)

        callback = Bot::Callback.new(
          id:         query.id,
          user_id:    query.sender_user_id,
          chat_id:    query.chat_id,
          message_id: query.message_id,
          data:       query.payload.data,
        )
        Thread.new do
          handler.call(callback)
        rescue => e
          STDERR.puts "td callback error: #{e.full_message}"
        end
      end
    end

    def job_reply_markup(_job_id)
      nil
    end

    # The id a sent text gets once Telegram has it: the one it is sent under is known only to this process, so a status edited by
    # a worker that outlives a restart of the bot would never be found, nor a status edited once Telegram has the message (many books
    # posting to one group wait over a minute for it). The sent id stays only when it takes longer than TEXT_SEND_TIMEOUT.
    def sent_id(result, chat_id:)
      id = result[:message_id].to_i
      return result unless id.positive?

      deadline = Time.now + TEXT_SEND_TIMEOUT
      sleep 0.1 until (outcome = self.class.message_send_outcomes[[chat_id, id]]) || Time.now >= deadline
      outcome&.message_id ? result.merge(message_id: outcome.message_id) : result
    end

    def wait_for_media_send(result, chat_id:, timeout:)
      response = SymMash.new(result)
      response.message_id = wait_for_media_sends(chat_id, [response.message_id.to_i], timeout: timeout).first.id
      response
    end

    def finish_media_messages(chat_id, messages)
      ids = messages.filter_map do |message|
        message.id if message.sending_state.is_a?(TD::Types::MessageSendingState::Pending)
      end
      sent = ids.zip(wait_for_media_sends(chat_id, ids, timeout: MEDIA_SEND_TIMEOUT)).to_h
      messages.map do |message|
        state = message.sending_state
        raise TD::Error.new(state.error) if state.is_a?(TD::Types::MessageSendingState::Failed)

        sent.fetch(message.id, message)
      end
    end

    def wait_for_media_sends(chat_id, message_ids, timeout:)
      raise 'TDLib failed to queue media message' unless message_ids.all?(&:positive?)

      pending  = message_ids.dup
      outcomes = {}
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      until pending.empty?
        pending.delete_if { |id| outcomes[id] = self.class.message_send_outcomes.delete([chat_id, id]) }
        break if pending.empty?

        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise "timed out waiting for media messages #{pending.join(', ')}" if now >= deadline

        sleep 0.1
      end
      error = outcomes.values.find(&:error)&.error
      raise error if error

      message_ids.map { |id| outcomes.fetch(id).message }
    ensure
      revoke_pending_media(chat_id, pending) if pending.present?
    end

    def revoke_pending_media(chat_id, ids)
      pending = ids.reject { |id| self.class.message_send_outcomes.delete([chat_id, id]) }
      return if pending.empty?

      return if td.delete_messages(chat_id: chat_id, message_ids: pending, revoke: true).value!(30)

      warn 'TDLib did not acknowledge pending media cancellation'
    rescue StandardError => e
      warn "TDLib failed to cancel pending media sends: #{e.message}"
    end
  end
end
