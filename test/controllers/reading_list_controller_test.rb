require "test_helper"

class ReadingListControllerTest < ActionDispatch::IntegrationTest
  setup do
    authenticate
  end

  test "reading list page loads with toolbar" do
    get admin_reading_list_url
    assert_response :success
    assert_select "#reading-list-toolbar"
    assert_select "#prev-btn"
    assert_select "#archive-btn"
    assert_select "#next-btn"
    assert_select "#reading-list-content"
  end

  test "article API returns correct JSON structure" do
    article = media_items(:article_unarchived)
    get admin_reading_list_article_url(id: article.id)
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal article.id, json["id"]
    assert_equal article.title, json["title"]
    assert_equal article.description, json["description"]
    assert_equal article.feed.title, json["feed_title"]
    assert_equal article.url, json["url"]
    assert_equal article.author, json["author"]
  end

  test "archive API archives article and returns success" do
    article = media_items(:article_unarchived)
    assert_not article.archived

    post admin_reading_list_archive_url(id: article.id)
    assert_response :success

    json = JSON.parse(response.body)
    assert json["success"]
    assert article.reload.archived
  end

  test "add_url answers 422 when there is no library for the url" do
    Library.where.not(type: "ReadingLibrary").destroy_all

    post admin_reading_list_add_url_url, params: { url: "https://www.youtube.com/watch?v=abc123" }

    assert_response :unprocessable_entity
    assert_match(/No library/, JSON.parse(response.body)["error"])
    assert_not MediaItem.exists?(url: "https://www.youtube.com/watch?v=abc123")
  end

  test "articles lists an item in several libraries once, with a matching total" do
    reading_library = libraries(:reading_list)
    shared = media_items(:high_priority_article)
    libraries(:one).media_items << shared # now in two libraries
    expected_ids = reading_library.media_items.reading_list.ids
    assert_includes expected_ids, shared.id

    get admin_reading_list_articles_url(per_page: 1)
    json = JSON.parse(response.body)
    assert_equal expected_ids.size, json["total"]

    # Walking every page yields each item exactly once
    seen = []
    1.upto(json["total"]) do |page|
      get admin_reading_list_articles_url(per_page: 1, page: page)
      seen += JSON.parse(response.body)["items"].map { |item| item["id"] }
    end
    assert_equal expected_ids.sort, seen.sort
    assert_equal seen.uniq, seen
  end

  test "archive API requires authentication" do
    reset!
    article = media_items(:article_unarchived)
    post admin_reading_list_archive_url(id: article.id)
    assert_response :redirect
    assert_redirected_to login_url
  end
end
