require 'rails_helper'

RSpec.describe Diarizer::TinyDiarize do
  let(:input) { Rails.root.join('spec/fixtures/media/silent-1s.mp4').to_s }

  def response_with_turns
    body = JSON.dump(
      language: 'English',
      segments: [
        { start: 0.0, end: 1.0, text: 'One.', speaker_turn_next: true },
        { start: 1.0, end: 2.0, text: 'Two.', speaker_turn_next: true },
        { start: 2.0, end: 3.0, text: 'Still two.', speaker_turn_next: true },
        { start: 3.0, end: 4.0, text: 'Four.', speaker_turn_next: false },
      ]
    )
    double(code: '200', body: body)
  end

  it 'parses segments without root text or word arrays and assigns a unique ID to each turn' do
    response = response_with_turns

    path = nil
    expect(Utils::HTTP).to receive(:post) do |url, params|
      expect(url).to eq('http://127.0.0.1:8081/inference')
      expect(params).to include(language: 'en', response_format: 'verbose_json', tinydiarize: 'true')
      path = params[:file].path
      response
    end

    output = described_class.diarize(input)

    expect(output).to be_a(Diarizer::Result)
    expect(output.segments).to all(be_a(Diarizer::Segment))
    expect(output.segments.map(&:speaker_id)).to eq([0, 1, 2, 3])
    expect(output.segments.map { |segment| [segment.start, segment.finish] }).to eq(
      [[0.0, 1.0], [1.0, 2.0], [2.0, 3.0], [3.0, 4.0]]
    )
    expect(File).not_to exist(path)
  end

  it 'reuses identities when the number of speakers is known' do
    allow(Utils::HTTP).to receive(:post).and_return(response_with_turns)

    output = described_class.diarize(input, speakers: 2)

    expect(output.segments.map(&:speaker_id)).to eq([0, 1, 0, 1])
  end

  it 'rejects an unpatched whisper.cpp server response' do
    response = double(
      code: '200',
      body: JSON.dump(segments: [{ start: 0.0, end: 1.0, text: 'No turn metadata.' }])
    )
    allow(Utils::HTTP).to receive(:post).and_return(response)

    expect { described_class.diarize(input) }.to raise_error(/did not return speaker_turn_next/)
  end

  it 'preserves HTTP failure errors' do
    allow(Utils::HTTP).to receive(:post).and_return(double(code: '503'))

    expect { described_class.diarize(input) }.to raise_error('diarization failed: 503')
  end
end
