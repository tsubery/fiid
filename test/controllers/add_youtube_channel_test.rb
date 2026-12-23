require "test_helper"

class AddYoutubeChannelTest < ActionDispatch::IntegrationTest
  URL = "https://www.youtube.com/channel/UCsJxlgjWIOcuEbOJZ591V3Q".freeze

  setup do
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    authenticate
    @library = Library.where.not(type: "ReadingLibrary").first
  end

  def add(url)
    # A recording of the real channel page
    VCR.use_cassette("fedguy-channel") { post "/admin/reading_list/add_url", params: { url: url }, as: :json }
    response.parsed_body
  end

  test "adding a channel's address follows it in the podcast library" do
    feeds(:fedguy_channel).destroy!
    result = nil
    assert_no_difference("MediaItem.count") { result = add(URL) }

    assert_response :success
    feed = YoutubeChannelFeed.find_by!(url: URL)
    assert_equal [@library], feed.libraries.to_a
    assert_equal "Joseph Wang - YouTube", feed.title
    assert_equal({ "success" => true, "created" => true, "feed_id" => feed.id, "message" => "Following Joseph Wang - YouTube" }, result)
  end

  test "a known channel is only added to the library, once" do
    feed = feeds(:fedguy_channel)
    assert_empty feed.libraries
    assert add(URL)["created"]

    result = add("#{URL}/videos")
    assert_equal "Already following Joseph Wang - YouTube", result["message"]
    assert_not result["created"]
    assert_equal [@library], feed.reload.libraries.to_a
    assert_equal 1, Feed.where(url: URL).count
  end

  test "the admin feed form accepts a handle" do
    page = %(<title>Some channel</title><link rel="alternate" type="application/rss+xml" title="RSS" href="https://www.youtube.com/feeds/videos.xml?channel_id=UCabc">)
    WebMock::API.stub_request(:get, %r{\Ahttps://www\.youtube\.com/(@handle|channel/UCabc)\z}).to_return(body: page)
    post "/admin/feeds", params: { feed: { url: "https://www.youtube.com/@handle", type: "", library_ids: [@library.id] } }
    feed = YoutubeChannelFeed.find_by!(url: "https://www.youtube.com/channel/UCabc")
    assert_redirected_to "/admin/feeds/#{feed.id}"
    assert_equal [@library], feed.libraries.to_a
  ensure
    WebMock.reset!
  end

  test "a channel that doesn't exist is reported" do
    VCR.use_cassette("non-existent-channel") do
      post "/admin/reading_list/add_url", params: { url: "https://www.youtube.com/channel/UC-hKNOj4P-Y8hR9QEHpZPi" }, as: :json
    end
    assert_response :unprocessable_content
    assert_match "no channel", response.parsed_body["error"]
  end

  test "without a podcast library nothing is created" do
    FeedsLibrary.delete_all
    LibrariesMediaItem.delete_all
    Library.where.not(type: "ReadingLibrary").delete_all
    assert_no_difference("Feed.count") { add(URL) }
    assert_response :unprocessable_content
    assert_match "No podcast library", response.parsed_body["error"]
  end
end
