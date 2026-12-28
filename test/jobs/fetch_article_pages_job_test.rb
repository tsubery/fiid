require "test_helper"

class FetchArticlePagesJobTest < ActiveJob::TestCase
  include WebMock::API

  teardown { WebMock.reset! }

  setup do
    @first = media_items(:article_unarchived)
    @second = media_items(:high_priority_article)
    stub_request(:get, /example\.com/).to_return(headers: { "Content-Type" => "text/html" }, body: "<p>Hi</p>")
  end

  test "fetches the pages of the given items" do
    FetchArticlePagesJob.perform_now([@first.id, @second.id])
    assert_equal [@first.id, @second.id].sort, ArticlePage.pluck(:media_item_id).sort
  end

  test "one failing item doesn't stop the others" do
    failing_id = @first.id
    original = ArticlePage.method(:store)
    ArticlePage.define_singleton_method(:store) { |item, response| item.id == failing_id ? raise("boom") : original.call(item, response) }
    FetchArticlePagesJob.perform_now([@first.id, @second.id])
    assert_equal [@second.id], ArticlePage.pluck(:media_item_id)
  ensure
    ArticlePage.singleton_class.send(:remove_method, :store)
    ArticlePage.define_singleton_method(:store, original)
    ArticlePage.private_class_method :store
  end

  test "downloads in the order of the list, and nothing twice" do
    ids = [@first.id, @second.id]
    [ids, ids.reverse].each do |order|
      ArticlePage.delete_all
      requested = []
      stub_request(:get, /example\.com/).to_return do |request|
        requested << request.uri.to_s
        { headers: { "Content-Type" => "text/html" }, body: "<p>Hi</p>" }
      end
      2.times { FetchArticlePagesJob.perform_now(order) }
      assert_equal order.map { |id| WebMock::Util::URI.normalize_uri(MediaItem.find(id).url).to_s }, requested
    end
  end

  test "keeps the pages of archived items, and downloads none for them" do
    ArticlePage.fetch(@first)
    [@first, @second].each { |item| item.update_columns(archived: true) }
    FetchArticlePagesJob.perform_now([@first.id, @second.id])
    assert_equal [@first.id], ArticlePage.pluck(:media_item_id)
    assert_equal "<p>Hi</p>", ArticlePage.sole.html
  end
end
