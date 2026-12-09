require 'rails_helper'

RSpec.describe VoiceActivity::HTTPBackend do
  let(:input) { Rails.root.join('spec/fixtures/media/silent-1s.mp4').to_s }
  let(:api) { URI.parse('http://127.0.0.1:9000') }

  it 'posts normalized audio and returns speech ranges' do
    response = double(code: '200', body: JSON.dump(segments: [{start: 0.1, end: 1.2}, {start: 3.0, end: 4.5}]))
    path = nil
    expect(Utils::HTTP).to receive(:post) do |url, params|
      expect(url).to eq('http://127.0.0.1:9000/v1/vad')
      expect(params[:file]).to be_a(File)
      path = params[:file].path
      response
    end

    output = described_class.detect(api, input)

    expect(output.intervals).to eq([
      Utils::TimeRanges::Interval.new(start: 0.1, finish: 1.2),
      Utils::TimeRanges::Interval.new(start: 3.0, finish: 4.5),
    ])
    expect(File).not_to exist(path)
  end

  it 'rejects malformed service output' do
    allow(Utils::HTTP).to receive(:post)
      .and_return(double(code: '200', body: JSON.dump(segments: [{start: 0.1}])))

    expect { described_class.detect(api, input) }
      .to raise_error(ArgumentError, 'voice activity detection returned malformed speech ranges')
  end

  it 'rejects invalid time ranges' do
    allow(Utils::HTTP).to receive(:post)
      .and_return(double(code: '200', body: JSON.dump(segments: [{start: 1.2, end: 0.1}])))

    expect { described_class.detect(api, input) }
      .to raise_error(ArgumentError, 'voice activity detection returned malformed speech ranges')
  end
end
