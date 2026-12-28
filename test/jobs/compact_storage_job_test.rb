require "test_helper"

class CompactStorageJobTest < ActiveSupport::TestCase
  # VACUUM can't run in the transaction that tests are usually wrapped in
  self.use_transactional_tests = false

  setup do
    now = Time.current
    rows = Array.new(300) do |i|
      { feed_id: feeds(:newsletter).id, guid: "compact-#{i}", url: "https://example.com/#{i}", description: content(i), created_at: now, updated_at: 3.days.ago }
    end
    MediaItem.insert_all!(rows)
    @items = MediaItem.where("guid LIKE 'compact-%'")
  end

  teardown do
    @items.delete_all
    %w[media_items article_pages].each { |table| MediaItem.connection.execute("VACUUM #{table}") }
  end

  def uncompressed
    MediaItem.where.not(description: "").count + ArticlePage.where.not(html: "").count
  end

  # Like an email with images: hardly compressible
  def content(number)
    "<p>é#{number}</p>" + Random.new(number).bytes(20_000).unpack1("H*")
  end

  test "compresses, shrinks the table, and changes nothing else" do
    updated_at = @items.order(:id).pluck(:updated_at)
    before = CompactStorageJob.status
    assert_equal [false, uncompressed], [before.running, before.uncompressed]

    CompactStorageJob.perform_now
    after = CompactStorageJob.status
    assert_equal [false, 0], [after.running, after.uncompressed]
    assert_operator after.table_bytes, :<, before.table_bytes * 0.75
    assert_equal updated_at, @items.order(:id).pluck(:updated_at)
    @items.find_each { |item| assert item.description == content(item.guid[/\d+/].to_i), "#{item.guid} changed" }

    # The oldest leave gaps at the start of the table
    @items.where(id: ..@items.order(:id).offset(180).first.id).delete_all
    CompactStorageJob.perform_now
    assert_operator CompactStorageJob.status.table_bytes, :<, after.table_bytes * 0.7
    @items.find_each { |item| assert item.description == content(item.guid[/\d+/].to_i), "#{item.guid} changed" }
  end

  test "does the same for article pages" do
    ids = @items.order(:id).ids
    # Bypasses the model, like a page from before compression
    ArticlePage.insert_all!(ids.each_with_index.map { |id, i| { media_item_id: id, html: content(i), url: "https://example.com/#{i}", fetched_at: 1.day.ago } })
    pages = CompactStorageJob.targets.find { |target| target.model == ArticlePage }
    before = pages.table_bytes
    assert_equal uncompressed, CompactStorageJob.status.uncompressed

    CompactStorageJob.perform_now
    assert_equal 0, uncompressed
    assert_operator pages.table_bytes, :<, before * 0.75
    ArticlePage.where(media_item_id: ids).find_each { |page| assert page.html == content(page.url[/\d+/].to_i), "#{page.url} changed" }
  end

  test "runs once at a time" do
    locked = Queue.new
    release = Queue.new
    other = Thread.new do
      MediaItem.with_connection do |connection|
        connection.select_value("SELECT pg_advisory_lock(#{CompactStorageJob::LOCK_ID})")
        locked << true
        release.pop
        connection.select_value("SELECT pg_advisory_unlock(#{CompactStorageJob::LOCK_ID})")
      end
    end
    locked.pop
    assert CompactStorageJob.status.running
    assert_no_changes(-> { CompactStorageJob.status.uncompressed }) { CompactStorageJob.perform_now }
  ensure
    release << true
    other.join
  end
end
