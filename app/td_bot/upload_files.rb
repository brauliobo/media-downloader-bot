require 'fileutils'

module TDBot
  class UploadFiles < TD::FileManager
    def initialize(client, dir)
      super(client)
      @dir = dir
    end

    def copy_to_safe_location(path)
      target = File.join(Utils::Tmp.dir(nil, @dir), File.basename(path))
      FileUtils.cp(path, target)
      target
    end

    def video_thumbnail(path)
      output = File.join(@dir, 'thumbnail.jpg')
      output if system('ffmpeg', '-loglevel', 'error', '-i', path, '-vf', 'thumbnail,scale=320:-1', '-frames:v', '1', output)
    end
  end
end
