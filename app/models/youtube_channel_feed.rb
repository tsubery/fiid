class YoutubeChannelFeed < YoutubeFeed
  # The start page of a channel or one of its tabs, by id, handle or older name
  PAGE_URL = %r{\Ahttps?://(?:www\.|m\.)?youtube\.com/((?:channel/|c/|user/|@)[^/?#\s]+)}i
  CANONICAL_URL = %r{\Ahttps://www\.youtube\.com/channel/[a-z0-9_\-]+\z}i
  RSS_LINK_SELECTOR = "link[rel='alternate'][type='application/rss+xml']"
  ID_FORMAT = /\A[a-z0-9_\-]+\z/i
  PAGE_TIMEOUT = 10

  class PageError < StandardError; end

  attr_writer :html_response

  def self.page_url?(url)
    PAGE_URL.match?(url.to_s)
  end

  # A channel page whose address isn't already the one feeds are stored with
  def self.needs_resolving?(url)
    page_url?(url) && !CANONICAL_URL.match?(url)
  end

  # Finds the feed of a channel by the RSS link on its page. Returns the
  # existing record if there is one, otherwise a new, unsaved one.
  def self.from_page(page_url)
    channel_id, page = resolve(page_url)
    feed = new(url: "https://www.youtube.com/feeds/videos.xml?channel_id=#{channel_id}")
    feed = find_by(url: feed.normalized_url) || feed
    # Any missing title, description and thumbnail come from the same page
    feed.html_response = page if page
    feed
  end

  # The address feeds are stored with, for any address of the channel
  def self.canonical_url(page_url)
    "https://www.youtube.com/channel/#{resolve(page_url).first}"
  end

  # Reads the channel's id from the RSS link on its page. Returns the id and the
  # response, or nil for the latter if that wasn't the channel's page.
  def self.resolve(page_url)
    path = page_url.to_s[PAGE_URL, 1]
    raise ArgumentError, "not a YouTube channel page: #{page_url.inspect}" unless path

    response = Typhoeus.get(
      "https://www.youtube.com/#{path}",
      timeout: PAGE_TIMEOUT, followlocation: true, maxredirs: 3, headers: { "User-Agent" => new.user_agent }
    )
    raise PageError, "YouTube has no channel at #{page_url}" if response.code == 404

    rss_url = response.code == 200 && Nokogiri::HTML(response.body).at_css(RSS_LINK_SELECTOR)&.[]("href")
    channel_id = parse_id(rss_url.to_s)
    logger.info("[YoutubeChannelFeed] #{page_url}: response code #{response.code}, RSS link #{rss_url.inspect}")
    if channel_id.nil? && path.start_with?("channel/")
      # E.g. a cookie consent page. The id is all that is needed.
      channel_id = path.delete_prefix("channel/")
      logger.warn("[YoutubeChannelFeed] no RSS link on #{page_url}, using the id in the address")
    end
    raise PageError, "Found no RSS feed on #{page_url} (response code #{response.code})" if channel_id.nil?
    raise PageError, "Unexpected channel id #{channel_id.inspect} on #{page_url}" unless channel_id.match?(ID_FORMAT)

    [channel_id, rss_url ? response : nil]
  end
  private_class_method :resolve

  def normalized_url
    html_url
  end

  def html_url
    "https://www.youtube.com/channel/#{youtube_id}"
  end

  def rss_url
    "https://www.youtube.com/feeds/videos.xml?channel_id=#{youtube_id}"
  end

  def self.parse_id(url)
    %r{\Ahttps://(www\.)?youtube.com/channel/([^/]+)} =~ url && ::Regexp.last_match(2) ||
      %r{\Ahttps://(www\.)?youtube.com/feeds/videos.xml\?channel_id=([^&]+)} =~ url && ::Regexp.last_match(2)
  end

  def recent_media_items(*)
    unless [200, 304].include?(rss_response.code)
      return network_error_message(rss_response)
    end

    return [] if rss_response.code == 304

    new_checksum =
      rss_response.headers.transform_keys(&:downcase)["etag"].presence ||
        Digest::MD5.hexdigest(rss_response.body)
    if new_checksum == etag
      []
    else
      self.etag = new_checksum # persisted by RetrieveFeedsJob once items are saved

      rss_entries.map do |rss_entry|
        media_items.find_by(guid: rss_entry[:guid]) ||
          media_items.find_by(url: rss_entry[:url]) ||
          media_items.new(
            author: rss_entry[:author] || '',
            description: rss_entry[:content] || '',
            guid: rss_entry[:guid],
            mime_type: MediaItem::VIDEO_MIME_TYPE,
            published_at: rss_entry[:published],
            thumbnail_url: rss_entry[:media_thumbnail_url] || '',
            title: [title, rss_entry[:title]].compact.join(" - "),
            url: rss_entry.fetch(:url)
          )
      end
    end
  rescue => e
    "Error fetching feed ##{id}: #{e.inspect}"
  end
end
