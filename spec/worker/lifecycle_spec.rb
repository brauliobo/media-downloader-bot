require 'rails_helper'

RSpec.describe Worker, 'lifecycle' do
  let(:msg)  { SymMash.new(from: {id: 123}, chat: {id: 123}, text: 'hello') }
  let(:dir)  { Dir.mktmpdir('worker-lifecycle-') }
  let(:service_class) do
    Class.new do
      attr_reader :sent, :edited, :deleted, :errors
      attr_accessor :failing_edits

      def initialize
        @edited  = []
        @deleted = []
        @errors  = []
        @failing_edits = 0
      end

      def send_message(_msg, text, **params)
        @sent = [text, params]
        SymMash.new(message_id: 789)
      end

      def edit_message(_msg, id, **params)
        raise 'cannot parse entities' if (@failing_edits -= 1) >= 0

        @edited << [id, params]
        true
      end

      def delete_message(_msg, id, **params) = @deleted << [id, params]
      def report_error(_msg, error, **_params) = @errors << error
    end
  end
  let(:service) { service_class.new }
  let(:worker)  { described_class.new(msg, service: service, job_id: 'job-id', tmpdir: dir, workdir_path: nil, skip_cleanup: nil) }

  after { FileUtils.remove_entry dir }

  describe 'the working directory' do
    it 'removes all files before returning' do
      path = worker.workdir do |work_dir|
        File.write(File.join(work_dir, 'output.bin'), 'data')
        work_dir
      end

      expect(path).to eq(File.join(dir, 'job-job-id'))
      expect(Dir.children(dir)).to be_empty
    end

    it 'removes all files if processing fails' do
      expect do
        worker.workdir do |path|
          File.write(File.join(path, 'partial'), 'data')
          raise IOError, 'failed'
        end
      end.to raise_error(IOError, 'failed')

      expect(Dir.children(dir)).to be_empty
    end

    it 'is named after the job, so the job finds its files again when it is taken after a stop' do
      path = nil
      expect { worker.workdir { |work_dir| File.write(File.join(path = work_dir, 'page-1.wav'), 'audio'); raise Bot::JobRestarted } }.to raise_error(Bot::JobRestarted)

      expect(path).to eq File.join(dir, 'job-job-id')
      described_class.new(msg, service: service, job_id: 'job-id', tmpdir: dir, workdir_path: nil, skip_cleanup: nil).workdir do |work_dir|
        expect(File.read(File.join(work_dir, 'page-1.wav'))).to eq 'audio'
      end
      expect(Dir.children(dir)).to be_empty
    end

    it 'removes a restarted anonymous workspace that no job can resume' do
      anonymous = described_class.new(msg, service: service, tmpdir: dir, workdir_path: nil, skip_cleanup: nil)

      expect { anonymous.workdir { raise Bot::JobRestarted } }.to raise_error(Bot::JobRestarted)

      expect(Dir.children(dir)).to be_empty
    end

    it 'gives the inputs of a job a directory of a fixed name, unless the work dir was chosen' do
      worker.workdir do |work_dir|
        expect(worker.send(:input_dir, work_dir)).to eq File.join(work_dir, 'input')
      end
      chosen = described_class.new(msg, service: service, job_id: 'job-id', tmpdir: dir, workdir_path: File.join(dir, 'out'), skip_cleanup: true)
      chosen.workdir { |work_dir| expect(chosen.send(:input_dir, work_dir)).not_to eq File.join(work_dir, 'input') }
    end

    it 'prunes orphaned workdirs and keeps running, queued and unrelated paths' do
      jobs    = Bot::Jobs.new(queue: 'workdir-spec')
      running = jobs.submit(msg)[:id]
      jobs.dequeue(worker: 'workdir-spec')
      queued  = jobs.submit(msg)[:id]
      orphan  = 'job-aaaaaaaaaaaaaaaa'
      keep    = ["job-#{running}", "job-#{queued}", 'job-unrelated']
      (keep + [orphan]).each { |name| Dir.mkdir(File.join(dir, name)) }
      file = 'job-bbbbbbbbbbbbbbbb'
      link = 'job-cccccccccccccccc'
      File.write(File.join(dir, file), 'file')
      File.symlink(File.join(dir, keep.last), File.join(dir, link))
      old = Time.now - 8.days
      keep.each { |name| File.utime(old, old, File.join(dir, name)) }

      described_class.prune_workdirs(root: dir)

      expect(Dir.children(dir)).to match_array(keep + [file, link])
    ensure
      [running, queued].compact.each { |id| jobs.finish(id) }
    end

    it 'is removed right away when the job is cancelled' do
      path = nil

      expect { worker.workdir { |work_dir| path = work_dir; raise Bot::JobCancelled } }.to raise_error(Bot::JobCancelled)
      expect(File.exist?(path)).to be false
    end

    it 'is kept when cleanup is skipped' do
      worker = described_class.new(msg, service: service, tmpdir: dir, workdir_path: nil, skip_cleanup: true)
      path   = nil
      worker.workdir { |work_dir| path = work_dir }

      expect(File.exist?(path)).to be true
    end
  end

  describe '#cleanup_input' do
    it 'removes only the files of the input inside the working directory' do
      worker.instance_variable_set(:@dir, dir)
      inside  = File.join(dir, 'video.mp4').tap { File.write(_1, '') }
      thumb   = File.join(dir, 'thumb.jpg').tap { File.write(_1, '') }
      outside = Tempfile.create('outside') { |file| file.path.tap { |path| File.write(path, '') } }
      input   = SymMash.new(fn_in: inside, fn_out: outside, thumb: thumb, uploads: [SymMash.new(fn_out: File.join(dir, 'part.mp4'))])
      File.write(File.join(dir, 'part.mp4'), '')

      worker.cleanup_input(input)

      expect(Dir.children(dir)).to be_empty
    end
  end

  describe 'the status line' do
    it 'falls back to plain text when the formatted status cannot be edited' do
      worker.send(:init_status)
      worker.st.add('working') do |line|
        service.failing_edits = 1
        line.keep.update 'step_one'
      end

      id, params = service.edited.last
      expect(id).to eq 789
      expect(params).to include(parse_mode: nil, text: 'step_one')
    end

    it 'falls back to plain text when the cancel control cannot be removed with formatting' do
      worker.send(:init_status)
      worker.st.add('working') { |line| line.keep.update 'step_one' }
      service.failing_edits = 1
      worker.send(:clear_cancel_button)

      expect(service.edited.last.last).to include(parse_mode: nil, cancel_job: false, force: true)
    end

    it 'is deleted when it empties' do
      worker.send(:init_status)
      worker.st.add('working') { |line| line.update 'step_one' }

      expect(service.deleted).to eq [[789, {wait: 0}]]
    end
  end

  describe '#process' do
    it 'tells the user when there is nothing to process' do
      allow(Processors::Router).to receive(:for_message).and_return(nil)

      worker.process

      expect(service.edited.map { |_, params| params[:text] }).to include('No URL or media provided')
    end

    it 'reports an unexpected failure' do
      allow(worker).to receive(:run).and_raise(IOError, 'boom')

      worker.process

      expect(service.errors.map(&:message)).to eq ['boom']
    end
  end

  describe 'a failing input' do
    let(:uploader) { instance_double(Worker::UploadCoordinator, upload_or_queue: nil) }
    let(:input)    { SymMash.new(info: {title: 'Clip'}) }

    def process_failing(error)
      processor = double(download_one: nil)
      allow(processor).to receive(:download_one).and_raise(error)
      allow(processor).to receive(:stl=)
      input.processor = processor
      worker.send(:init_status)
      order = Worker::UploadOrder.new(1)
      worker.process_input(input, pos: 0, total: 1, order: order, uploader: uploader)
      order.wait(0)
    end

    it 'shows the message meant for the user and moves on' do
      error = Class.new(StandardError) { def user_message = 'Video unavailable' }.new('internal')

      expect(process_failing(error)).to be(false)
      expect(service.errors).to eq [error]
      expect(service.edited.map { |_, params| params[:text] }.join).to include('Video unavailable')
    end

    it 'shows a generic processing error otherwise' do
      error = IOError.new('closed stream')

      expect(process_failing(error)).to be(false)
      expect(service.errors).to eq [error]
      expect(service.edited.map { |_, params| params[:text] }.join).to include('Processing error')
    end
  end

  describe 'captions' do
    it 'uses the media caption limit when the service has none' do
      expect(worker.caption_limit).to eq Bot::MsgHelpers::MEDIA_CAPTION_LIMIT
    end

    it 'uses the limit of the service' do
      allow(service).to receive(:max_caption).and_return(4096)

      expect(worker.caption_limit).to eq 4096
    end

    it 'shares the limit between the items of an album' do
      allow(service).to receive(:max_caption).and_return(100)
      inputs = Array.new(2) { SymMash.new }
      allow(worker).to receive(:caption_for) { |_input, max:| "caption of #{max}" }

      expect(worker.album_caption(inputs)).to eq "caption of 49\n\ncaption of 49"
    end
  end
end
