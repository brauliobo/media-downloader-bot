require 'rails_helper'

RSpec.describe Diarizer::HTTPBackend do
  let(:input) { Rails.root.join('spec/fixtures/media/silent-1s.mp4').to_s }
  let(:api) { URI.parse('http://127.0.0.1:9000') }

  it 'posts normalized audio and an explicit speaker count' do
    response = double(
      code: '200',
      body: JSON.dump(segments: [{start: 0.1, end: 1.2, speaker_id: 'SPEAKER_00'}])
    )
    path = nil
    expect(Utils::HTTP).to receive(:post) do |url, params|
      expect(url).to eq('http://127.0.0.1:9000/v1/diarize')
      expect(params[:file]).to be_a(File)
      path = params[:file].path
      expect(params[:speakers]).to eq('2')
      response
    end

    output = described_class.diarize(api, input, speakers: 2)

    expect(output).to be_a(Diarizer::Result)
    expect(output.segments.first).to have_attributes(
      start: 0.1, finish: 1.2, speaker_id: 'SPEAKER_00'
    )
    expect(File).not_to exist(path)
  end

  it 'rejects malformed service output' do
    response = double(code: '200', body: JSON.dump(segments: [{start: 0.1, end: 1.2}]))
    allow(Utils::HTTP).to receive(:post).and_return(response)

    expect { described_class.diarize(api, input) }.to raise_error(/malformed speaker segments/)
  end

  it 'rejects invalid time ranges' do
    response = double(
      code: '200',
      body: JSON.dump(segments: [{start: 1.2, end: 0.1, speaker_id: 'SPEAKER_00'}])
    )
    allow(Utils::HTTP).to receive(:post).and_return(response)

    expect { described_class.diarize(api, input) }.to raise_error(/malformed speaker segments/)
  end
end
