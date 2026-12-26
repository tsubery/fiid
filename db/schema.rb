# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_26_000000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "action_mailbox_inbound_emails", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "message_checksum", null: false
    t.string "message_id", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "message_checksum"], name: "index_action_mailbox_inbound_emails_uniqueness", unique: true
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "article_pages", force: :cascade do |t|
    t.bigint "media_item_id", null: false
    t.text "html", default: "", null: false
    t.text "url", null: false
    t.string "error", default: "", null: false
    t.datetime "fetched_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.binary "html_br"
    t.index ["media_item_id"], name: "index_article_pages_on_media_item_id", unique: true
  end

  create_table "feeds", force: :cascade do |t|
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.string "description", default: "", null: false
    t.string "etag", default: "", null: false
    t.text "fetch_error_message", default: "", null: false
    t.integer "historical_item_count", default: 0, null: false
    t.string "last_modified", default: "", null: false
    t.datetime "last_sync", precision: nil
    t.integer "priority", default: 100, null: false
    t.string "thumbnail_url", default: "", null: false
    t.string "title", default: "", null: false
    t.string "type", default: "", null: false
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.index ["priority"], name: "index_feeds_on_priority"
    t.index ["url"], name: "index_feeds_on_url"
  end

  create_table "feeds_libraries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "feed_id", null: false
    t.json "filter", default: "{}", null: false
    t.bigint "library_id", null: false
    t.datetime "updated_at", null: false
    t.index ["feed_id"], name: "index_feeds_libraries_on_feed_id"
    t.index ["library_id"], name: "index_feeds_libraries_on_library_id"
  end

  create_table "libraries", force: :cascade do |t|
    t.boolean "archive", default: false, null: false
    t.boolean "audio", default: false
    t.string "author", default: "", null: false
    t.datetime "created_at", null: false
    t.text "description", default: "", null: false
    t.integer "episode_count", default: 200, null: false
    t.string "thumbnail_url", default: "", null: false
    t.string "title", default: "", null: false
    t.string "type", default: "", null: false
    t.datetime "updated_at", null: false
    t.boolean "video", default: true, null: false
  end

  create_table "libraries_media_items", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "library_id", null: false
    t.bigint "media_item_id", null: false
    t.datetime "updated_at", null: false
    t.index ["library_id", "media_item_id"], name: "index_libraries_media_items_on_library_id_and_media_item_id", unique: true
    t.index ["library_id"], name: "index_libraries_media_items_on_library_id"
    t.index ["media_item_id"], name: "index_libraries_media_items_on_media_item_id"
  end

  create_table "media_items", force: :cascade do |t|
    t.boolean "archived", default: false, null: false
    t.string "author", default: "", null: false
    t.string "copy_url", default: "", null: false
    t.datetime "created_at", null: false
    t.text "description", default: "", null: false
    t.integer "duration_seconds"
    t.bigint "feed_id", null: false
    t.string "guid", null: false
    t.string "mime_type", default: "", null: false
    t.datetime "published_at", precision: nil
    t.boolean "reachable"
    t.string "sent_to", default: "", null: false
    t.string "thumbnail_url", default: "", null: false
    t.string "title", default: "", null: false
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.binary "description_br"
    t.index ["archived"], name: "index_media_items_on_archived", where: "(archived = false)"
    t.index ["feed_id", "guid"], name: "index_media_items_on_feed_id_and_guid", unique: true
    t.index ["feed_id"], name: "index_media_items_on_feed_id"
    t.index ["sent_to"], name: "index_media_items_on_sent_to", where: "((sent_to)::text <> ''::text)"
  end

  create_table "passkeys", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "external_id", null: false
    t.string "label", null: false
    t.string "public_key", null: false
    t.bigint "sign_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["external_id"], name: "index_passkeys_on_external_id", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "article_pages", "media_items", on_delete: :cascade
  add_foreign_key "feeds_libraries", "feeds", on_delete: :cascade
  add_foreign_key "feeds_libraries", "libraries", on_delete: :cascade
  add_foreign_key "libraries_media_items", "libraries", on_delete: :cascade
  add_foreign_key "libraries_media_items", "media_items", on_delete: :cascade
  add_foreign_key "media_items", "feeds", on_delete: :cascade
end
