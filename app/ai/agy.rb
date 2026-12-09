module AI
  class Agy
    extend JSONPrompt

    BIN    = ENV.fetch('AGY_BIN', 'agy')
    MODEL  = ENV['AGY_MODEL']
    EFFORT = ENV['AGY_EFFORT']

    def self.prompt(text, model: MODEL, effort: EFFORT)
      cmd = [BIN, '--disable-slash-commands', '--output-format', 'text']
      cmd += ['--model', model] unless model.to_s.strip.empty?
      cmd += ['--effort', effort] unless effort.to_s.strip.empty?
      cmd << "--print=#{text}"

      out, err, st = Sh.run(cmd, chdir: Utils::Tmp.root)
      unless st.success?
        detail = err.strip.empty? ? out.strip : err.strip
        raise "agy failed (#{st.exitstatus}): #{detail}"
      end

      out.strip
    end
  end
end
