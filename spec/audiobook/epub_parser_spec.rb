require 'rails_helper'

RSpec.describe Audiobook::Parsers::Epub do
  def build_epub(dir)
    oebps = File.join(dir, 'OEBPS')
    meta  = File.join(dir, 'META-INF')
    FileUtils.mkdir_p([oebps, meta])
    File.write(File.join(dir, 'mimetype'), 'application/epub+zip')
    File.write(File.join(meta, 'container.xml'), <<~XML)
      <?xml version="1.0"?>
      <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles>
          <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles>
      </container>
    XML
    File.write(File.join(oebps, 'styles.css'), <<~CSS)
      .title { font-size: 24pt; font-weight: bold; text-align: center; }
      .chapter { font-size: 22pt; font-weight: bold; text-align: center; color: #112233; font-family: Georgia; }
      .heading { font-size: 16pt; font-weight: bold; }
      .body { font-size: 12pt; }
    CSS
    File.write(File.join(oebps, 'chapter.xhtml'), <<~XHTML)
      <?xml version="1.0" encoding="UTF-8"?>
      <html xmlns="http://www.w3.org/1999/xhtml">
        <head><link rel="stylesheet" href="styles.css" type="text/css"/></head>
        <body>
          <p class="title">Book Title</p>
          <p class="chapter">Chapter One</p>
          <p class="heading">A Short Heading</p>
          <p class="body">A body paragraph that stays body because it has enough words in it.</p>
          <p class="body">Another body paragraph continues the story with more words here.</p>
          <p class="chapter">Chapter Two</p>
          <p class="body">More body text so twelve point remains the dominant size overall.</p>
          <p class="body">Final body paragraph after the heading with enough words to stay body.</p>
        </body>
      </html>
    XHTML
    File.write(File.join(oebps, 'content.opf'), <<~XML)
      <?xml version="1.0"?>
      <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="2.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:identifier id="BookId">id1</dc:identifier>
          <dc:title>Test</dc:title>
          <dc:language>en</dc:language>
        </metadata>
        <manifest>
          <item id="css" href="styles.css" media-type="text/css"/>
          <item id="ch1" href="chapter.xhtml" media-type="application/xhtml+xml"/>
        </manifest>
        <spine>
          <itemref idref="ch1"/>
        </spine>
      </package>
    XML
    epub = File.join(dir, 'book.epub')
    system('zip', '-q', '-X', '-r', epub, 'mimetype', 'META-INF', 'OEBPS', chdir: dir)
    epub
  end

  def build_markup_epub(dir, body)
    oebps = File.join(dir, 'OEBPS')
    meta  = File.join(dir, 'META-INF')
    FileUtils.mkdir_p([oebps, meta])
    File.write(File.join(dir, 'mimetype'), 'application/epub+zip')
    File.write(File.join(meta, 'container.xml'), <<~XML)
      <?xml version="1.0"?>
      <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
      </container>
    XML
    File.write(File.join(oebps, 'chapter.xhtml'), <<~XHTML)
      <?xml version="1.0" encoding="UTF-8"?>
      <html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>#{body}</body></html>
    XHTML
    File.write(File.join(oebps, 'content.opf'), <<~XML)
      <?xml version="1.0"?>
      <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="2.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:identifier id="BookId">id1</dc:identifier><dc:title>Test</dc:title><dc:language>en</dc:language>
        </metadata>
        <manifest><item id="ch1" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="ch1"/></spine>
      </package>
    XML
    epub = File.join(dir, 'book.epub')
    system('zip', '-q', '-X', '-r', epub, 'mimetype', 'META-INF', 'OEBPS', chdir: dir)
    epub
  end

  def epub_with_cover(dir, source)
    body = source == :front_page ? '<img src="art.png"/>' : '<p>Chapter</p>'
    path = build_markup_epub(dir, body)
    opf  = File.join(dir, 'OEBPS/content.opf')
    xml  = File.read(opf)
    xml.sub!('</metadata>', '<meta name="cover" content="art"/></metadata>') if source == :metadata
    properties = source == :manifest ? ' properties="cover-image"' : ''
    xml.sub!('</manifest>', %(<item id="art" href="art.png" media-type="image/png"#{properties}/></manifest>))
    File.write(opf, xml)
    system('magick', '-size', '400x640', 'xc:navy', 'OEBPS/art.png', chdir: dir, exception: true)
    system('zip', '-q', path, 'OEBPS/content.opf', 'OEBPS/art.png', chdir: dir, exception: true)
    path
  end

  %i[metadata manifest front_page].each do |source|
    it "renders the #{source} cover through the book thumbnail pipeline" do
      Dir.mktmpdir do |dir|
        data  = described_class.parse(epub_with_cover(dir, source))
        book  = Audiobook::Book.new(pages: [], metadata: data.metadata, translate: false)
        thumb = book.thumb(dir: dir, base: 'sample')
        expect(thumb).to be_present
        expect(Sh.run(['identify', '-format', '%m %wx%h', thumb]).first).to eq('JPEG 200x320')
      end
    end
  end

  it 'attaches an EPUB cover to the generated audio only' do
    Dir.mktmpdir do |dir|
      fake_tts
      fake_llm(lang: 'en')

      yaml, audio = Audiobook.generate_uploads(epub_with_cover(dir, :manifest), dir: dir, stl: nil)

      expect(yaml.thumb).to be_nil
      expect(File).to exist(audio.thumb)
    end
  end

  it 'leaves a book without a cover alone' do
    Dir.mktmpdir do |dir|
      expect(described_class.parse(build_epub(dir)).metadata.cover).to be_nil
    end
  end

  it 'reads a paragraph once when an exporter wraps it in nested divs' do
    Dir.mktmpdir do |dir|
      markup = '<div class="fmtx1"><div class="calibre8"><div class="tx">Then we broke for lunch.</div></div></div>' \
               '<div class="fmtx1"><div class="tx">After the break the session began.</div></div>'
      data = Audiobook::Parsers::Epub.parse(build_markup_epub(dir, markup))
      texts = data.content.lines.map(&:text)

      expect(texts.count { |text| text.include?('broke for lunch') }).to eq(1)
      expect(texts).to contain_exactly('Then we broke for lunch.', 'After the break the session began.')
    end
  end

  it 'extracts a quoted paragraph once instead of through every ancestor block' do
    Dir.mktmpdir do |dir|
      path = build_markup_epub(dir, '<blockquote><p>Quoted sentence here.</p></blockquote><ul><li><p>Item text.</p></li></ul>')
      texts = described_class.extract_data(path).content.lines.map(&:text)

      expect(texts.count('Quoted sentence here.')).to eq(1)
      expect(texts.count('Item text.')).to eq(1)
    end
  end

  it 'keeps hard breaks as separate lines' do
    Dir.mktmpdir do |dir|
      path = build_markup_epub(dir, '<p>First bullet<br/>Second bullet<br/>Third bullet</p>')
      texts = described_class.extract_data(path).content.lines.map(&:text)

      expect(texts).to include('First bullet', 'Second bullet', 'Third bullet')
    end
  end

  it 'maps EPUB CSS classes onto the generic line style' do
    Dir.mktmpdir do |dir|
      path = build_epub(dir)
      data = described_class.extract_data(path)
      chapter = data.content.lines.find { |line| line.text == 'Chapter One' }

      expect(chapter.text).to eq('Chapter One')
      expect(chapter.font_size).to eq(22)
      expect(chapter.bold).to be(true)
      expect(chapter.alignment).to eq(:center)
      expect(chapter.color).to eq('#112233')
      expect(chapter.font_name).to eq('Georgia')
    end
  end

  it 'classifies CSS-styled EPUB chapters through Book' do
    fake_llm

    Dir.mktmpdir do |dir|
      path = build_epub(dir)
      book = Audiobook::Book.from_input(path, opts: SymMash.new(includeall: true), translate: false)
      yaml_path = File.join(dir, 'book.yml')
      book.write(yaml_path)
      yaml = YAML.safe_load(File.read(yaml_path))

      expect(book.items.grep(Audiobook::Section).map(&:text)).to include('Chapter One', 'Chapter Two')
      expect(yaml['outline'].map { |entry| [entry['text'], entry['role']] }).to include(
        ['Chapter One', 'chapter'], ['Chapter Two', 'chapter']
      )
    end
  end

  it 'extracts title, author, and normalized language from OPF metadata' do
    Dir.mktmpdir do |dir|
      path = build_markup_epub(dir, '<p>Olá mundo.</p>')
      data = described_class.extract_data(path)

      expect(data.metadata.title).to eq('Test')
      expect(data.metadata.language).to eq('en')
    end
  end
end
