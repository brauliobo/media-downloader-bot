module EpubFixture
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
end
