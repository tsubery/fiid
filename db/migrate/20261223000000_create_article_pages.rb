class CreateArticlePages < ActiveRecord::Migration[8.0]
  def change
    create_table :article_pages do |t|
      t.references :media_item, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.text :html, null: false, default: ""
      t.text :url, null: false
      t.string :error, null: false, default: ""
      t.datetime :fetched_at, null: false
      t.timestamps
    end
  end
end
