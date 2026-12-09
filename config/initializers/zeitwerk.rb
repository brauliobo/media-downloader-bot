Rails.autoloaders.each do |autoloader|
  autoloader.inflector.inflect(
    'ai'               => 'AI',
    'bs_roformer'      => 'BSRoformer',
    'cli'              => 'CLI',
    'coqui_tts'        => 'CoquiTTS',
    'drb_service'      => 'DRbService',
    'drb_transport'    => 'DRbTransport',
    'f5_tts'           => 'F5TTS',
    'ffmpeg'           => 'FFmpeg',
    'http'             => 'HTTP',
    'http_backend'     => 'HTTPBackend',
    'http_client'      => 'HTTPClient',
    'http_manager'     => 'HTTPManager',
    'http_service'     => 'HTTPService',
    'http_transport'   => 'HTTPTransport',
    'hymt2'            => 'HyMT2',
    'json_prompt'      => 'JSONPrompt',
    'json_schema'      => 'JSONSchema',
    'mdx_net'          => 'MDXNet',
    'moss_tts'         => 'MossTTS',
    'nllb_serve'       => 'NLLBServe',
    'outetts'          => 'OuteTTS',
    'td_bot'           => 'TDBot',
    'tts'              => 'TTS',
    'vtt'              => 'VTT'
  )
end

# tdlib is only bundled for the TD_BOT process; these need it at load time
unless ENV['TD_BOT']
  td_only = %w[app/bot/td_bot.rb app/td_bot/post_editor.rb app/td_bot/post_editor app/td_bot/message_sender.rb app/td_bot/upload_files.rb]
  Rails.autoloaders.main.ignore(*td_only.map { |path| Rails.root.join(path) })
end
