require "test_helper"

class ReadControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include WebMock::API

  teardown { WebMock.reset! }

  setup do
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    @library = libraries(:reading_list)
    @article = media_items(:high_priority_article)
    authenticate
  end

  def add_article(feed: feeds(:newsletter), **attributes)
    @added = @added.to_i + 1
    id = MediaItem.insert({
      feed_id: feed.id, guid: "added-#{@added}", url: "https://site.example/#{@added}", title: "Added #{@added}",
      mime_type: "text/html", created_at: @added.minutes.ago, updated_at: Time.current, **attributes
    }).first["id"]
    LibrariesMediaItem.insert({ library_id: @library.id, media_item_id: id })
    MediaItem.find(id)
  end

  def listed(**params)
    get read_articles_url(params)
    assert_response :success
    response.parsed_body
  end

  test "everything private requires signing in" do
    reset!
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    [read_path, read_articles_path, read_article_content_path(@article)].each do |path|
      get path
      assert_redirected_to login_url, path
    end
    post read_article_archive_path(@article)
    assert_redirected_to login_url
    delete read_article_archive_path(@article)
    assert_redirected_to login_url
    assert_not @article.reload.archived
  end

  test "is only served on the admin subdomain" do
    host! ENV.fetch("HOSTNAME")
    get "/read"
    assert_response :not_found
  end

  test "the page loads scripts only from this site and its own import map" do
    get read_url
    assert_response :success
    policy = response.headers["Content-Security-Policy"]
    nonce = css_select("script[type=importmap]").first["nonce"]
    assert nonce.present?
    assert_includes policy, "script-src 'self' 'nonce-#{nonce}'"
    assert_includes policy, "default-src 'none'"

    css_select("script[src], link[rel=stylesheet]").each do |tag|
      path = (tag["src"] || tag["href"]).split("?").first
      assert Rails.public_path.join(path.delete_prefix("/")).file?, path
    end
  end

  test "the import map covers every import and every file exists" do
    get read_url
    imports = JSON.parse(css_select("script[type=importmap]").first.text)["imports"]
    imports.each_value { |url| assert Rails.public_path.join(url.split("?").first.delete_prefix("/")).file?, url }
    Dir[Rails.public_path.join("read-app/*.js")].each do |file|
      File.read(file).scan(/^import .*?from "([^"]+)";/).flatten.each { |name| assert_includes imports, name, file }
    end
  end

  test "the service worker controls the page and keeps every file" do
    reset!
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    get read_service_worker_url
    assert_response :success
    assert_equal "/read", response.headers["Service-Worker-Allowed"]
    assert_match "javascript", response.media_type
    files = JSON.parse(response.body[/const FILES = (\[.*\]);/, 1]).map { |file| file.split("?").first }
    present = Dir[Rails.public_path.join("read-app/**/*")].select { |f| File.file?(f) }.map { |f| f.delete_prefix(Rails.public_path.to_s) }
    assert_equal present.sort, files.sort
  end

  test "the manifest is valid" do
    get read_manifest_url
    assert_response :success
    assert_equal "/read", JSON.parse(response.body)["start_url"]
  end

  test "lists unarchived articles of the reading list by priority, newest first" do
    newer = add_article
    older = add_article
    add_article(archived: true)
    add_article(mime_type: "video/mp4")

    json = listed
    assert_equal [@article, newer, older].map(&:id), json["articles"].map { |a| a["id"] }
    assert_equal 3, json["total"]
    assert_not json["has_more"]
  end

  test "drops the feed's name from titles, and never returns an empty one" do
    add_article(title: "Newsletter - Big news")
    add_article(title: "")
    assert_equal ["High Priority Article", "Big news", "Untitled"], listed["articles"].map { |a| a["title"] }
  end

  test "tells the feed of each article, for grouping them" do
    added = add_article
    feed_ids = listed["articles"].to_h { |a| a.values_at("id", "feed_id") }
    assert_equal({ @article.id => @article.feed_id, added.id => added.feed_id }, feed_ids)
  end

  test "pages by offset without repeating or skipping articles" do
    (ReadController::PAGE_SIZE + 4).times { add_article }
    first = listed
    assert first["has_more"]
    second = listed(offset: first["articles"].size)
    assert_not second["has_more"]
    ids = (first["articles"] + second["articles"]).map { |a| a["id"] }
    assert_equal ReadController::PAGE_SIZE + 5, ids.uniq.size
    assert_equal ids.uniq, ids
  end

  test "filters by age" do
    recent = add_article
    add_article(created_at: 3.days.ago)
    @article.update_columns(created_at: 4.days.ago)
    assert_equal [recent.id], listed(days: 2)["articles"].map { |a| a["id"] }
  end

  test "listing queues the pages that aren't stored yet, but not emails" do
    add_article(sent_to: "newsletter@example.com")
    stored = add_article
    ArticlePage.create!(media_item: stored, url: stored.url, html: "<p>x</p>", fetched_at: Time.current)

    assert_enqueued_with(job: FetchArticlePagesJob, args: [[@article.id]]) { listed }
  end

  test "tells which feeds a browser has to fetch" do
    feed = Feed.find(Feed.insert({
      url: "https://scrape.example/list", type: "BrowserFetchedWebScrapeFeed", title: "S",
      config: { article_link_selector: "a" }, created_at: Time.current, updated_at: Time.current
    }).first["id"])
    assert_empty listed["scrape_feeds"]
    FeedsLibrary.insert({ feed_id: feed.id, library_id: @library.id })
    assert_equal [feed.url], listed["scrape_feeds"]
    assert_empty listed(offset: 1)["scrape_feeds"]
    feed.update_columns(last_sync: 1.hour.ago)
    assert_empty listed["scrape_feeds"]
  end

  test "emails and items on our own address are shown as stored" do
    email = add_article(sent_to: "newsletter@example.com", description: "<html>mail</html>")
    notes = add_article(url: "http://admin.#{ENV.fetch('HOSTNAME')}/admin/media_items/1", description: "<html>notes</html>")
    { email => "<html>mail</html>", notes => "<html>notes</html>" }.each do |item, html|
      get read_article_content_url(item)
      assert_equal({ "kind" => "document", "html" => html }, response.parsed_body)
    end
  end

  test "a lookalike host is not our own" do
    item = add_article(url: "https://not#{ENV.fetch('HOSTNAME')}/a")
    get read_article_content_url(item, prefetch: 1)
    assert_equal "pending", response.parsed_body["kind"]
  end

  test "opening an article downloads its page" do
    stub_request(:get, @article.url).to_return(headers: { "Content-Type" => "text/html" }, body: "<p>Full</p>")
    get read_article_content_url(@article)
    assert_response :success
    assert_equal(
      { "kind" => "page", "html" => "<p>Full</p>", "url" => @article.url, "error" => "", "summary" => @article.description },
      response.parsed_body
    )
    assert_includes response.headers["Cache-Control"], "no-store"
  end

  test "prefetching never waits for another site" do
    get read_article_content_url(@article, prefetch: 1)
    assert_response :accepted
    assert_equal "pending", response.parsed_body["kind"]
    assert_not_requested :get, @article.url
  end

  test "archives and restores without saving the item again" do
    # Saving would download the images again, and fail for this invalid url
    @article.update_columns(url: "http://example.com/it's", description: "<html><img src='https://img.example/a.png'></html>")
    post read_article_archive_url(@article)
    assert_response :no_content
    assert @article.reload.archived
    assert_empty listed["articles"]

    delete read_article_archive_url(@article)
    assert_response :no_content
    assert_not @article.reload.archived
  end

  test "archiving needs a csrf token, and the page has a valid one" do
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    post read_article_archive_url(@article)
    assert_response :unprocessable_content
    assert_not @article.reload.archived

    get read_url
    token = css_select("meta[name=csrf-token]").first["content"]
    post read_article_archive_url(@article), headers: { "X-CSRF-Token" => token }
    assert_response :no_content
    get read_service_worker_url
    assert_response :success
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  test "an article that no longer exists is not found" do
    post read_article_archive_url(id: 0)
    assert_response :not_found
  end
end
