# Existing rows are compressed by CompactStorageJob. Adding the columns is
# instant.
class AddCompressedTextColumns < ActiveRecord::Migration[8.1]
  COLUMNS = { media_items: :description, article_pages: :html }.freeze

  def up
    COLUMNS.each { |table, column| add_column table, "#{column}_br", :binary }
  end

  def down
    COLUMNS.each do |table, column|
      rows = Class.new(ActiveRecord::Base) { self.table_name = table }
      rows.where.not("#{column}_br" => nil).find_each(batch_size: 100) do |row|
        row.update_columns(column => CompressedText.inflate(row["#{column}_br"]))
      end
      remove_column table, "#{column}_br"
    end
  end
end
