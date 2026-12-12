module Bot
  module ChatHistory
    def self.fetch(bot, chat_id:, filter:, topic_id: nil)
      found  = {}
      cursor = 0
      loop do
        page = bot.chat_messages(chat_id: chat_id, topic_id: topic_id, filter: filter, from_message_id: cursor, limit: 100)
        fresh = page.reject { |message| found.key?(message[:id]) }
        break if fresh.empty?

        fresh.each { |message| found[message[:id]] = message }
        cursor = fresh.map { |message| message[:id] }.min
      end
      found.values.sort_by { |message| message[:id] }
    end
  end
end
