require "test_helper"

class CompressedTextTest < ActiveSupport::TestCase
  TEXT = "<p>caf\u00e9 \u{1F600}</p>\n" * 200

  def new_item(**attributes)
    feeds(:newsletter).media_items.create!(
      { guid: SecureRandom.hex, url: "https://example.com/x", title: "t", mime_type: "text/plain", description: TEXT }.merge(attributes)
    )
  end

  # What the database holds, without the model
  def stored(item)
    MediaItem.connection.select_rows("SELECT description, octet_length(description_br) FROM media_items WHERE id = #{item.id}").first
  end

  test "is stored compressed and read as it was" do
    item = new_item
    assert_equal TEXT, item.description
    item = MediaItem.find(item.id)
    assert_equal TEXT, item.description
    assert_equal Encoding::UTF_8, item.description.encoding
    assert_not item.changed?, "reading isn't a change"

    text, compressed = stored(item)
    assert_equal "", text
    assert_operator compressed, :<, TEXT.bytesize / 10
  end

  test "content from before is read, and compressed when saved" do
    item = media_items(:two)
    original = stored(item).first
    assert_predicate original, :present?
    assert_equal original, item.description

    item.update!(archived: true)
    assert_equal "", stored(item).first
    assert_equal original, MediaItem.find(item.id).description
  end

  test "can be changed and emptied" do
    item = new_item
    item.update!(description: "short")
    assert_equal "short", MediaItem.find(item.id).description
    item.update!(description: "")
    assert_equal "", MediaItem.find(item.id).description
    assert_equal ["", nil], stored(item)
  end

  test "writes that bypass the model win over older content" do
    item = new_item
    item.update_columns(description: "newer")
    assert_equal "newer", MediaItem.find(item.id).description
    item.update!(title: "x")
    assert_equal ["", "newer"], [stored(item).first, MediaItem.find(item.id).description]
  end

  test "damaged content raises instead of looking empty" do
    item = new_item
    item.update_columns(description_br: "garbage")
    assert_raises(Brotli::Error) { MediaItem.find(item.id).description }
  end

  test "pages of articles are compressed, and failures have none" do
    page = ArticlePage.create!(media_item: new_item, html: TEXT, url: "https://example.com", fetched_at: Time.current)
    assert_equal ["", TEXT], [page.reload[:html], page.html]
    ArticlePage.upsert({ media_item_id: page.media_item_id, url: "https://example.com", error: "HTTP 500", fetched_at: Time.current, **ArticlePage.compressed_html("") },
                       unique_by: :media_item_id)
    assert_equal "", page.reload.html
  end
end
