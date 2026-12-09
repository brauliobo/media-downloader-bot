class Zipper
  # Operations on audio files on their own: joined, converted for a model, floored or sped up.
  module AudioOps
    # What the speech models take: 16 kHz mono.
    SPEECH = { sample_rate: 16_000, channels: 1 }.freeze

    module_function

    # The joined audio has the sample rate asked, or the highest of the inputs'.
    def concat(inputs, outfile, sample_rate: nil, stl: nil, ffmpeg: nil, ffmpeg_factory: nil)
      return FileUtils.cp inputs.first, outfile if inputs.one? && File.extname(inputs.first) == File.extname(outfile)

      builder = FFmpeg.resolve(ffmpeg, ffmpeg_factory)
      signatures = inputs.map { |input| Prober.audio_signature input, ffmpeg: builder }
      Utils::Tmp.dir('concat-') do |dir|
        listfile = File.join dir, 'concat.txt'
        File.write listfile, inputs.map { |path| Utils::Safety.concat_manifest_path path }.join("\n")

        sample_rate ||= signatures.map { |signature| signature[:sample_rate].to_i }.max
        copy = copy_safe?(signatures, sample_rate)
        arguments = {
          inputs: copy ? listfile : inputs,
          output: outfile,
          copy:   copy,
          label:  'FFmpeg concat failed',
        }
        arguments[:sample_rate] = sample_rate if !copy && sample_rate.to_i.positive?

        begin
          builder.concat_audio(**arguments)
        rescue Sh::Error
          raise 'FFmpeg concat failed'
        end
      end

      outfile
    end

    # Joins the inputs into outfile, which exists only whole (a killed run leaves none), then drops the `consumed` ones: the parts
    # are not needed once their sum is there, and a book's parts are many times its size.
    def join(inputs, outfile, consumed: [], **options)
      Utils::Atomic.write(outfile) { |part| concat(inputs, part, **options) }
      FileUtils.rm_f(consumed)
      outfile
    end

    # Copying needs inputs that are all the same, and already at the sample rate wanted.
    def copy_safe?(signatures, sample_rate)
      signatures.none?(&:empty?) && signatures.uniq.one? && signatures.first[:sample_rate].to_i == sample_rate
    end

    def add_floor!(wav_path, amplitude:, loudness_lufs:, sample_rate: 22_050, ffmpeg: nil, ffmpeg_factory: nil)
      Utils::Atomic.write(wav_path) do |output|
        FFmpeg.resolve(ffmpeg, ffmpeg_factory).add_audio_floor(
          input: wav_path, output: output, amplitude: amplitude, loudness_lufs: loudness_lufs,
          sample_rate: sample_rate, label: 'Failed to add audiobook audio floor'
        )
      end
    end

    # The audio at `output`, encoded with the codec at the bitrate and sped up if a speed is asked.
    def compress(input, output, codec:, bitrate:, speed: nil, min_duration: nil, ffmpeg: nil, ffmpeg_factory: nil)
      speed = speed.to_f
      FFmpeg.resolve(ffmpeg, ffmpeg_factory).reencode_audio(
        input: input, output: output, codec: codec, bitrate: bitrate, speed: (speed if speed.positive? && speed != 1),
        min_duration: min_duration, label: 'Failed to compress audio'
      )
      output
    end

    def with_wav(path, sample_rate: nil, channels: nil, ffmpeg: nil, ffmpeg_factory: nil, &block)
      with_audio('.wav', block) do |output|
        FFmpeg.resolve(ffmpeg, ffmpeg_factory).audio_to_wav(
          input: path, output: output, sample_rate: sample_rate, channels: channels, label: 'ffmpeg failed'
        )
      end
    end

    def with_speech_wav(path, **options, &block) = with_wav(path, **SPEECH, **options, &block)

    def with_copy(path, ffmpeg: nil, ffmpeg_factory: nil, &block)
      with_audio('.mka', block) do |output|
        FFmpeg.resolve(ffmpeg, ffmpeg_factory).extract_copy_audio(input: path, output: output, label: 'ffmpeg failed')
      end
    end

    def with_audio(extension, consumer)
      Utils::Tmp.file('audio-', extension) do |output|
        begin
          yield output
        rescue Sh::Error
          raise 'ffmpeg failed'
        end
        File.open(output, &consumer)
      end
    end
  end
end
