module Audiobook
  class EpubCover
    def self.from_file(path) = from_book(Parsers::Epub.read_book(path))

    def self.from_book(book)
      image = book.cover_image || front_image(book)
      return unless image

      bytes = image.read
      new(bytes) if Utils::Thumb.image?(bytes)
    end

    def self.front_image(book)
      page = book.guide&.cover&.item || book.each_page_on_spine.first
      return unless page
      return page if page.media_type.start_with?('image/')

      body = Nokogiri::HTML(page.read).at('body')
      return unless body && body.text.blank?

      images = body.css('img, image')
      return unless images.one?

      image = images.first
      src   = image['src'] || image['href'] || image['xlink:href']
      return if src.blank?

      path = page.href.join(src).normalize
      book.manifest.items.find { |item| item.href.normalize == path }
    end

    def initialize(bytes) = @bytes = bytes

    def thumbnail(dir:, base:)
      output = File.join(dir, "#{base}-cover")
      source = "#{output}.jpg"
      File.binwrite(source, @bytes)
      Utils::Thumb.process(SymMash.new(thumbnail: source), base_filename: output, local: true)
    end
  end
end
