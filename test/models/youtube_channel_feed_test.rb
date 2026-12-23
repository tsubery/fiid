require "test_helper"

class YoutubeChannelFeedTest < ActiveSupport::TestCase
  include WebMock::API

  teardown { WebMock.reset! }

  RSS_LINK = %(<link rel="alternate" type="application/rss+xml" title="RSS" href="%s">).freeze

  def stub_channel_page(path, body: "", status: 200)
    stub_request(:get, "https://www.youtube.com/#{path}").to_return(status: status, body: body)
  end

  test "recognizes channel pages only" do
    %w[
      https://www.youtube.com/channel/UCJQDMU452iv0HOn86BP0YOQ
      https://youtube.com/channel/UCJQDMU452iv0HOn86BP0YOQ/videos
      http://m.youtube.com/@handle?view=0
      https://www.youtube.com/c/name
      https://www.youtube.com/user/name
    ].each { |url| assert YoutubeChannelFeed.page_url?(url), url }

    %w[
      https://www.youtube.com/watch?v=2gqjFoVkHbo
      https://www.youtube.com/playlist?list=PLp-wXwmbv3z9XdaOhE_ylHMJrybGl2yzq
      https://www.youtube.com/shorts/2gqjFoVkHbo
      https://www.youtube.com/channel/
      https://notyoutube.com/channel/UCJQDMU452iv0HOn86BP0YOQ
      https://example.com/?u=https://www.youtube.com/channel/UCJQDMU452iv0HOn86BP0YOQ
    ].each { |url| assert_not YoutubeChannelFeed.page_url?(url), url }
    assert_not YoutubeChannelFeed.page_url?(nil)
  end

  test "uses the RSS link on the page, whatever the address looks like" do
    page = "<title>Some channel</title>" + format(RSS_LINK, "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc-_1")
    request = stub_channel_page("@handle", body: page)

    feed = YoutubeChannelFeed.from_page("https://m.youtube.com/@handle/videos?view=0")
    assert feed.new_record?
    feed.save!
    assert_equal "https://www.youtube.com/channel/UCabc-_1", feed.url
    assert_equal "Some channel", feed.title
    assert_requested request, times: 1 # the page isn't downloaded again for the title
  end

  test "finds the feed if it was already added" do
    page = format(RSS_LINK, "https://www.youtube.com/feeds/videos.xml?channel_id=UCsJxlgjWIOcuEbOJZ591V3Q")
    stub_channel_page("@fedguy", body: page)
    assert_equal feeds(:fedguy_channel), YoutubeChannelFeed.from_page("https://www.youtube.com/@fedguy")
  end

  test "falls back to the id in the address when the page has no RSS link" do
    [["<title>Before you continue</title>", 200], ["", 429]].each do |body, status|
      stub_channel_page("channel/UCabc", body: body, status: status)
      assert_equal "UCabc", YoutubeChannelFeed.from_page("https://www.youtube.com/channel/UCabc?x=1").youtube_id
    end
  end

  test "a feed created with any channel address becomes the channel's feed" do
    page = "<title>Some channel</title>" + format(RSS_LINK, "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc-_1")
    stub_channel_page("@handle", body: page)
    stub_channel_page("channel/UCabc-_1", body: page)

    %w[https://www.youtube.com/@handle https://m.youtube.com/@handle/videos https://www.youtube.com/channel/UCabc-_1?sub_confirmation=1].each do |url|
      feed = Feed.create!(url: url, type: "RssFeed")
      assert_equal ["YoutubeChannelFeed", "https://www.youtube.com/channel/UCabc-_1", "Some channel"], [feed.type, feed.url, feed.title], url
      assert_equal "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc-_1", Feed.find(feed.id).rss_url
    end
  end

  test "a feed for a channel that doesn't exist is not created" do
    stub_channel_page("@gone", status: 404)
    feed = Feed.new(url: "https://www.youtube.com/@gone")
    assert_not feed.save
    assert_match "no channel", feed.errors[:url].first
  end

  test "a feed saved with a handle before is repaired on its next sync" do
    id = Feed.insert({ url: "https://www.youtube.com/@handle", type: "RssFeed", title: "x", created_at: Time.current, updated_at: Time.current }).first["id"]
    stub_channel_page("@handle", status: 500)
    RetrieveFeedsJob.perform_now(id)
    assert_match "response code 500", Feed.find(id).fetch_error_message

    WebMock.reset!
    stub_channel_page("@handle", status: 200, body: format(RSS_LINK, "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc"))
    RetrieveFeedsJob.perform_now(id)
    assert_equal ["YoutubeChannelFeed", "https://www.youtube.com/channel/UCabc"], Feed.where(id: id).pick(:type, :url)
  end

  test "explains why a channel can't be added" do
    stub_channel_page("channel/UCgone", status: 404)
    stub_channel_page("@nolink", body: "<title>Hi</title>")
    stub_channel_page("@odd", body: format(RSS_LINK, "https://www.youtube.com/feeds/videos.xml?channel_id=$(id)"))
    { "channel/UCgone" => /no channel/, "@nolink" => /no RSS feed/, "@odd" => /Unexpected channel id/ }.each do |path, message|
      error = assert_raises(YoutubeChannelFeed::PageError) { YoutubeChannelFeed.from_page("https://www.youtube.com/#{path}") }
      assert_match message, error.message
    end
    assert_raises(ArgumentError) { YoutubeChannelFeed.from_page("https://www.youtube.com/watch?v=2gqjFoVkHbo") }
  end
end
