require 'tmpdir'
require 'securerandom'
require 'fileutils'
require 'digest'

module Utils
  # Scratch paths and subprocess environments for the current job.
  module Tmp
    module_function

    def root = scope || Dir.tmpdir

    def scope = Thread.current.thread_variable_get(:tmp_scope)

    def env(overrides = nil)
      dir = scope
      dir ? { 'TMPDIR' => dir }.merge(overrides || {}) : overrides
    end

    def dir(prefix, parent = nil, &block) = Dir.mktmpdir(prefix, parent || root, &block)

    # A unique path that does not exist yet, for tools that create their own output.
    def path(prefix, ext = '') = File.join(root, "#{prefix}#{SecureRandom.hex(6)}#{ext}")

    # Yields a unique path and removes whatever was written there.
    def file(prefix, ext = '')
      target = path(prefix, ext)
      yield target
    ensure
      FileUtils.rm_rf(target)
    end

    def within(dir)
      previous = scope
      Thread.current.thread_variable_set(:tmp_scope, dir)
      yield dir
    ensure
      Thread.current.thread_variable_set(:tmp_scope, previous)
    end

    # Like +dir+, but inside +within+ (a job) the directory is named by +key+, what the work is about, and an interrupted block
    # leaves it: the same work run again, in the same job, resumes in it. It is removed once the block ends well.
    def resumable(prefix, key, &block)
      job = scope
      return dir(prefix, &block) unless job

      FileUtils.mkdir_p(path = File.join(job, "#{prefix}#{digest(key)}"))
      prune_interrupted(path)
      yield(path).tap { FileUtils.rm_rf(path) }
    end

    # What a stopped run left half written (see Atomic): nothing in the dir that is there is half a file.
    def prune_interrupted(dir) = FileUtils.rm_rf(Dir.glob(File.join(dir, '**', "#{Atomic::PREFIX}*"), File::FNM_DOTMATCH))

    # The text +file+ yields under +key+ (what else the text depends on), computed once per job even if the job restarts.
    def cached(name, file, **key)
      job = scope
      return yield unless job

      path = File.join(job, name, digest([Digest::SHA256.file(file).hexdigest, key]))
      return File.read(path) if File.exist?(path)

      FileUtils.mkdir_p(File.dirname(path))
      yield.tap { |text| Utils::Atomic.write(path) { |part| File.write(part, text) } }
    end

    def digest(key) = Digest::SHA256.hexdigest(key.to_json)[0, 24]
  end
end
