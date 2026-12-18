require "test_helper"

class RetrieveFeedsJobTest < ActiveJob::TestCase
  test "successfull new youtube channel feed" do
    feed = feeds(:fedguy_channel)
    library = feed.libraries.create(title: :library1)
    assert_nil feed.last_sync
    assert_equal 0, feed.media_items.count
    VCR.use_cassette("fedguy-channel") do
      RetrieveFeedsJob.new.perform(feed.id)
    end
    feed.reload
    assert_equal 15, feed.media_items.count
    assert_equal 15, library.media_items.count
    assert_in_delta feed.last_sync, Time.current, 5
    assert_equal "", feed.fetch_error_message

    last_item = feed.media_items.last
    last_item_url = last_item.url
    last_item.destroy!
    feed.update(etag: 'foo')
    # last item recognized as new and restored
    VCR.use_cassette("fedguy-channel") do
      RetrieveFeedsJob.new.perform(feed.id)
    end
    feed.reload
    assert_equal "", feed.fetch_error_message
    assert_equal 15, feed.media_items.count
    assert_equal 15, library.media_items.count
    assert_in_delta feed.last_sync, Time.current, 5
    assert_equal last_item_url, feed.media_items.last.url
    assert_equal "", feed.fetch_error_message
  end

  test "non existent channel feed" do
    feed = feeds(:malformed_channel)
    library = feed.libraries.create(title: :library1)
    assert_nil feed.last_sync
    assert_equal 0, feed.media_items.count
    VCR.use_cassette("non-existent-channel") do
      RetrieveFeedsJob.new.perform(feed.id)
      feed.reload
      assert_equal 0, feed.media_items.count
      assert_equal 0, library.media_items.count
      assert_nil feed.last_sync
      assert_equal "Error fetching feed ##{feed.id}: response code 404, message: No error", feed.fetch_error_message

      feed.update!(url: feed.url + 'g') # restore missing character
      RetrieveFeedsJob.new.perform(feed.id)
      feed.reload

      # Remove error message when successful
      assert_in_delta feed.last_sync, Time.current, 5
      assert_equal 15, feed.media_items.count
      assert_equal "", feed.fetch_error_message
    end
  end

  test "successfull new youtube playlist feed" do
    feed = feeds(:playlist)
    library = feed.libraries.create(title: :library1)
    assert_nil feed.last_sync
    assert_equal 0, feed.media_items.count
    RetrieveFeedsJob.new.perform(feed.id)
    feed.reload
    assert_equal 25, feed.media_items.count
    assert_equal 25, library.media_items.count
    assert_equal "https://www.youtube.com/watch?v=Jm_lAk4u5uA", feed.media_items.first.url
    assert_equal "https://www.youtube.com/watch?v=vPuyDbQwfHs", feed.media_items.last.url
    assert_in_delta feed.last_sync, Time.current, 5
    assert_equal "", feed.fetch_error_message

    last_item = feed.media_items.last
    last_item_url = last_item.url
    last_item.destroy!
    feed.update!(etag: '')
    # last item recognized as new and restored
    RetrieveFeedsJob.new.perform(feed.id)
    feed.reload
    assert_equal "", feed.fetch_error_message
    assert_equal 25, feed.media_items.count
    assert_equal 25, library.media_items.count
    assert_equal "https://www.youtube.com/watch?v=Jm_lAk4u5uA", feed.media_items.first.url
    assert_equal "https://www.youtube.com/watch?v=vPuyDbQwfHs", feed.media_items.last.url
    assert_in_delta feed.last_sync, Time.current, 5
    assert_equal last_item_url, feed.media_items.last.url
    assert_equal "", feed.fetch_error_message
  end

  test "new rss feed does not load old articles" do
    feed = feeds(:doomberg)
    library = feed.libraries.create(title: :readinglist, type: "ReadingLibrary")
    VCR.use_cassette("doomberg") do
      RetrieveFeedsJob.new.perform(feed.id)
    end
    feed.reload
    assert_equal 20, feed.media_items.count
    assert_equal 0, library.media_items.count
    assert_equal "", feed.fetch_error_message
    assert_in_delta feed.last_sync, Time.current, 5

    # as if the articles are new
    feed.media_items.destroy_all
    feed.update(etag: 'foo')
    VCR.use_cassette("doomberg") do
      RetrieveFeedsJob.new.perform(feed.id)
    end
    feed.reload
    assert_equal 20, feed.media_items.count
    assert_equal 20, library.media_items.count
    assert_in_delta feed.last_sync, Time.current, 5
  end

  # --- The etag must only be saved once every new item is stored ---

  ScrapeResponse = Struct.new(:code, :body, :headers, :return_message)

  def scrape_page(*links)
    "<html><head><title>Scraped</title></head><body>" +
      links.map { |href| %(<a class="article" href="#{href}">#{href}</a>) }.join +
      "</body></html>"
  end

  def scrape_feed(selector:, library:)
    feed = WebScrapeFeed.create!(
      url: "https://scrape.example.com/list",
      title: "Scraped",
      historical_item_count: 10,
      config: { "article_link_selector" => selector }
    )
    feed.libraries << library
    feed
  end

  def serve(feed, body)
    feed.instance_variable_set(:@html_response, ScrapeResponse.new(200, body, {}, ""))
  end

  test "an error after the checksum is computed does not save the etag" do
    library = Library.create!(title: "lib")
    feed = scrape_feed(selector: "a.wrong", library: library)
    page = scrape_page("/a", "/b")

    serve(feed, page)
    RetrieveFeedsJob.new.refresh_feed(feed)
    feed.reload
    assert_match(/matched 0 items/, feed.fetch_error_message)
    assert_equal "", feed.etag, "etag saved although nothing was ingested"

    # Fixing the selector picks the items up from the very same page
    feed.update!(config: { "article_link_selector" => "a.article" })
    serve(feed, page)
    RetrieveFeedsJob.new.refresh_feed(feed)
    feed.reload
    assert_equal "", feed.fetch_error_message
    assert_equal Digest::MD5.hexdigest(page), feed.etag
    assert_equal 2, feed.media_items.count
    assert_equal 2, library.media_items.count
  end

  test "an item that fails to save keeps the old etag and is retried next sync" do
    library = Library.create!(title: "lib")
    feed = scrape_feed(selector: "a.article", library: library)
    # An apostrophe fails MediaItem's url format validation
    page = scrape_page("/good", "/it's-bad")

    2.times do
      serve(feed, page)
      RetrieveFeedsJob.new.refresh_feed(feed)
      feed.reload
      assert_equal "", feed.etag, "etag saved although an item failed"
      assert_match(/1 of \d new item\(s\) failed to save/, feed.fetch_error_message)
      assert_match(/it's-bad/, feed.fetch_error_message)
      assert_equal ["https://scrape.example.com/good"], feed.media_items.pluck(:url), "good item saved exactly once"
      assert_equal 1, library.media_items.count
    end
  end

  test "an exception during a sync does not save the etag" do
    feed = feeds(:doomberg)
    feed.update!(etag: "old")
    feed.define_singleton_method(:recent_media_items) do |**|
      self.etag = "new"
      raise "boom"
    end

    RetrieveFeedsJob.new.refresh_feed(feed)
    feed.reload
    assert_equal "old", feed.etag
    assert_match(/boom/, feed.fetch_error_message)
  end

  test "a database error on one item does not abort the others" do
    library = Library.create!(title: "lib")
    feed = feeds(:doomberg)
    feed.libraries << library
    feed.update!(last_sync: 1.day.ago)

    broken = feed.media_items.new(guid: "broken", url: "https://example.com/broken", mime_type: "text/html")
    # A failing statement aborts the Postgres transaction unless it runs in a savepoint
    broken.define_singleton_method(:save) { |**| self.class.connection.execute("SELECT 1/0") }
    good = feed.media_items.new(guid: "good", url: "https://example.com/good", mime_type: "text/html", title: "Good")
    feed.define_singleton_method(:recent_media_items) { |**| self.etag = "new"; [broken, good] }

    RetrieveFeedsJob.new.refresh_feed(feed)
    feed.reload
    assert_equal ["good"], feed.media_items.pluck(:guid)
    assert_equal [good.id], library.media_items.pluck(:id)
    assert_match(/"broken": ActiveRecord::StatementInvalid/, feed.fetch_error_message)
    assert_equal "", feed.etag
  end
end
