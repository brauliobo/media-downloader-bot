require 'tempfile'

class Subtitler
  module WhisperCpp

    mattr_accessor :api
    self.api = URI.parse ENV['WHISPER_CPP_SERVER'] if ENV['WHISPER_CPP_SERVER']

    # Transcribe an audio file using whisper.cpp.
    # Params:
    #   path        – path to audio file
    #   merge_words – when true (default) contiguous tokens without a leading
    #                 space are merged into a single word and their timings
    #                 are combined (start of first, end of last). This fixes
    #                 whisper.cpp artefact where a single Portuguese word is
    #                 emitted as two tokens (e.g. " test" + "ando").
    #   **extra     – passed directly to whisper.cpp
    def transcribe path, merge_words: true, **extra
      transcribe_with_params(path, merge_words: merge_words, language: 'auto', **extra)
    end

    protected

    def transcribe_with_params path, merge_words:, language: nil, **extra
      subtitle = Zipper::AudioOps.with_speech_wav(path) do |file|
        params = {
          file:            file,
          temperature:     '0.0',
          **extra,
          response_format: 'verbose_json'
        }
        params[:language] = language if language

        transcript = infer(params)
        # A gap is too short to detect the language of, and a wrong guess there transcribes it in another one.
        language = Language::Code.normalize(transcript.language) || params[:language]
        DroppedSpeech.new(transcript, audio: file.path) do |gap|
          infer(params.merge(language: language, offset_t: (gap.start * 1000).round, duration: ((gap.finish - gap.start) * 1000).round))
        end.call
      end

      subtitle.replace_language!(Language::Code.normalize(subtitle.language))
      merge_split_words!(subtitle) if merge_words
      subtitle
    end

    private

    def infer params
      url = "#{api.scheme}://#{api.host}:#{api.port}/inference"
      res = Utils::HTTP.post(url, params)
      Utils::HTTP.assert_ok!(res, 'whisper.cpp')

      Subtitle.from_whisper_verbose_json(res.body)
    end

    def merge_split_words!(subtitle)
      subtitle.merge_split_words!
    end
  end
end
