require "test_helper"

class ArticlePageTest < ActiveSupport::TestCase
  include WebMock::API

  teardown { WebMock.reset! }

  setup do
    @item = media_items(:high_priority_article)
  end

  def stub_page(**response)
    stub_request(:get, @item.url).to_return(
      { status: 200, headers: { "Content-Type" => "text/html; charset=utf-8" }, body: "<p>Hello</p>" }.merge(response)
    )
  end

  test "downloads a page once" do
    request = stub_page
    2.times { assert_equal "<p>Hello</p>", ArticlePage.fetch(@item).html }

    page = ArticlePage.sole
    assert_equal "", page.error
    assert_requested request, times: 1
  end

  test "stores why a page could not be downloaded" do
    {
      { status: 403 } => "HTTP 403",
      { headers: { "Content-Type" => "application/pdf" } } => "not a web page (application/pdf)",
      { headers: {} } => "not a web page (no content type)",
      { body: "" } => "empty page",
      { body: "x" * (ArticlePage::MAX_BYTES + 1) } => "larger than 5 MB"
    }.each do |response, error|
      ArticlePage.delete_all
      stub_page(**response)
      page = ArticlePage.fetch(@item)
      assert_equal error, page.error
      assert_equal "", page.html
    end
  end

  test "a site that does not answer is an error, not an exception" do
    stub_request(:get, @item.url).to_timeout
    assert_match(/timed out|could not connect/, ArticlePage.fetch(@item).error)
  end

  test "retries a failed download only after a while" do
    failing = stub_page(status: 500)
    2.times { ArticlePage.fetch(@item) }
    assert_requested failing, times: 1

    stub_page
    travel ArticlePage::RETRY_FAILED_AFTER + 1.minute do
      assert_equal "", ArticlePage.fetch(@item).error
      assert_equal "<p>Hello</p>", ArticlePage.sole.html
    end
  end

  test "converts other encodings to utf-8" do
    stub_page(headers: { "Content-Type" => "text/html; charset=windows-1252" }, body: "caf\xE9 \x93q\x94".b)
    assert_equal "café “q”", ArticlePage.fetch(@item).html
  end

  test "finds the encoding in the page" do
    body = %(<html><head><meta charset="iso-8859-1"></head>caf\xE9).b
    stub_page(headers: { "Content-Type" => "text/html" }, body: body)
    assert_includes ArticlePage.fetch(@item).html, "café"
  end

  test "stores pages with unknown encodings, broken bytes and NULs" do
    stub_page(headers: { "Content-Type" => "text/html; charset=nonsense" }, body: "a\xFFb\u0000c".b)
    assert_equal "a\uFFFDbc", ArticlePage.fetch(@item).html
  end

  test "is deleted with its media item" do
    stub_page
    ArticlePage.fetch(@item)
    @item.libraries.clear
    @item.destroy!
    assert_equal 0, ArticlePage.count
  end

  test "refuses anything but a saved media item" do
    assert_raises(ArgumentError) { ArticlePage.fetch(MediaItem.new) }
    assert_raises(ArgumentError) { ArticlePage.fetch(nil) }
  end
end
