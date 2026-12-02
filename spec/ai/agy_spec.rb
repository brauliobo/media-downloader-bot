require 'rails_helper'

RSpec.describe AI::Agy do
  let(:schema) { AI::JSONSchema.object(text: { type: 'string' }) }
  let(:ok_status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

  it 'invokes agy in print mode and returns the stripped output' do
    expect(Open3).to receive(:capture3) do |*cmd, **opts|
      expect(cmd).to eq([
        described_class::BIN,
        '--disable-slash-commands',
        '--output-format', 'text',
        '--print=prompt text'
      ])
      expect(opts).to eq(chdir: Dir.tmpdir)

      [" answer\n", '', ok_status]
    end

    expect(described_class.prompt('prompt text', model: nil, effort: nil)).to eq('answer')
  end

  it 'passes --model and --effort when given' do
    expect(Open3).to receive(:capture3) do |*cmd, **_opts|
      expect(cmd).to include('--model', 'test-model', '--effort', 'low', '--print=hi')
      ['ok', '', ok_status]
    end

    expect(described_class.prompt('hi', model: 'test-model', effort: 'low')).to eq('ok')
  end

  it 'validates JSON output against the provided schema' do
    allow(described_class).to receive(:prompt).and_return('{"text":"ok"}')

    expect(described_class.json_prompt('return json', schema: schema)).to eq('text' => 'ok')
  end

  it 'raises when agy returns JSON that does not match the schema' do
    allow(described_class).to receive(:prompt).and_return('{"other":"bad"}')

    expect { described_class.json_prompt('return json', schema: schema) }
      .to raise_error(/schema validation failed/)
  end

  it 'raises when agy exits with an error' do
    failed = instance_double(Process::Status, success?: false, exitstatus: 1)
    allow(Open3).to receive(:capture3).and_return(['', 'rate limited', failed])

    expect { described_class.prompt('prompt text') }.to raise_error('agy failed (1): rate limited')
  end
end
