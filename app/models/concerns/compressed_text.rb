require "brotli"

# Stores a text column compressed. Postgres compresses large values itself, but
# far less, and not at all when it finds a sample of them doesn't shrink, like
# emails with embedded images.
#
#   compresses :description, quality: 10
#
# needs the text column "description" and the binary column "description_br".
# Either holds the content, never both: rows from before, and rows written
# without going through the model, have it in the text column. SQL conditions on
# the text column therefore don't find much.
module CompressedText
  extend ActiveSupport::Concern

  class_methods do
    # Call it after other before_save callbacks that change the text.
    def compresses(name, quality:)
      raise ArgumentError, "Brotli has qualities 0 to 11, got #{quality.inspect}" unless (0..11).cover?(quality)

      binary = :"#{name}_br"

      define_method(name) do
        text = self[name]
        return text unless text == "" && self[binary]

        CompressedText.inflate(self[binary])
      end

      define_method(:"#{name}=") do |value|
        self[binary] = nil
        self[name] = value
      end

      # Column values for writes that bypass the model
      define_singleton_method(:"compressed_#{name}") do |text|
        { name => "", binary => text.empty? ? nil : CompressedText.deflate(text, quality: quality) }
      end

      before_save do
        next if self[name].blank?

        self.class.public_send(:"compressed_#{name}", self[name]).each { |column, value| self[column] = value }
      end
    end
  end

  def self.deflate(text, quality:)
    data = Brotli.deflate(text, quality: quality, mode: :text)
    # The text isn't kept anywhere else
    raise "Brotli didn't give back the #{text.bytesize} bytes it was given" unless Brotli.inflate(data) == text.b

    data
  end

  def self.inflate(data)
    Brotli.inflate(data).force_encoding(Encoding::UTF_8)
  end
end
