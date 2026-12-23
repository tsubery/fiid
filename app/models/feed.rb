class Feed < ApplicationRecord
  store_accessor :config, :article_link_selector, :article_link_attribute, :podchaser_guest_name

  # Every STI type, listed by hand: Feed.descendants only knows classes that
  # are already loaded, so without eager loading (development, tests outside
  # CI) it was empty and nothing got polled. test/models/feed_test.rb fails
  # when a *_feed.rb model is missing here.
  TYPES = %w[
    BrowserFetchedWebScrapeFeed
    EtagFeed
    IncomingEmailFeed
    PersonalFeed
    PocketFeed
    PodcastShowNotesFeed
    PodchaserGuestFeed
    RssFeed
    WebScrapeFeed
    YoutubeChannelFeed
    YoutubeFeed
    YoutubePlaylistFeed
  ].freeze

  def self.types
    TYPES.map(&:constantize)
  end

  scope :pollable, -> { where(type: Feed.types.select(&:poll?).map(&:name)) }

  has_and_belongs_to_many :libraries
  has_many :media_items
  before_validation :resolve_youtube_channel
  before_validation :set_type
  before_validation :normalize_url
  before_validation :fill_missing_details
  after_create :associate_previous_media_items
  after_create :refresh_later
  validates :historical_item_count, numericality: { greater_than_or_equal_to: 0 }
  validates :priority, numericality: { greater_than_or_equal_to: 0 }
  validate :article_link_attribute_only_on_web_scrape_feed

  def article_link_attribute_only_on_web_scrape_feed
    return if article_link_attribute.blank?
    return if is_a?(WebScrapeFeed)

    errors.add(:article_link_attribute, "is only allowed on WebScrapeFeed")
  end

  def user_agent
    # Cloudflare protection sometimes blocks default user agent
    "Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Gecko/20100101 Firefox/115.0".freeze
  end

  def request_headers
    {
      "User-Agent" => user_agent,
    }.merge(
      etag.present? ? { "If-None-Match" => etag } : {}
    )
  end

  def refresh_later
    RetrieveFeedsJob.perform_later(id)
  end

  def associate_previous_media_items
    if self.class.name != type
      becomes(type.constantize).associate_previous_media_items
    end
  end

  # Signifies it needs to be manually refreshed periodically
  def self.poll?
    true
  end

  def fill_missing_details
    if self.class.name != type
      becomes(type.constantize).fill_missing_details
    end
  end

  def normalized_url
    # overriden elsewhere
    url
  end

  def normalize_url
    target_url = if self.class.name != type && type.present?
                   becomes(type.constantize).normalized_url
                 else
                   normalized_url
                 end
    self.url = target_url if target_url != url
  end

  MANUALLY_TYPED_FEED_NAMES = %w[EtagFeed PersonalFeed WebScrapeFeed BrowserFetchedWebScrapeFeed PodcastShowNotesFeed].freeze

  # Addresses like youtube.com/@name say nothing about the feed; the channel's
  # page does. Also repairs feeds saved with such an address before.
  def resolve_youtube_channel
    return if MANUALLY_TYPED_FEED_NAMES.include?(type)
    return unless YoutubeChannelFeed.needs_resolving?(url)

    page_url = url
    self.url = YoutubeChannelFeed.canonical_url(page_url)
    logger.info("[Feed] ##{id || 'new'}: #{page_url} is the channel #{url}")
  rescue YoutubeChannelFeed::PageError => e
    logger.error("[Feed] ##{id || 'new'}: #{e.message}")
    # Must not keep a saved feed from recording its sync errors
    errors.add(:url, e.message) if new_record? || url_changed?
  end

  def set_type
    url = self.url || ''
    return if MANUALLY_TYPED_FEED_NAMES.include?(type)

    self.type = podchaser_guest_name.present? && PodchaserGuestFeed.name ||
                YoutubePlaylistFeed.parse_id(url) && YoutubePlaylistFeed.name ||
                YoutubeChannelFeed.parse_id(url) && YoutubeChannelFeed.name ||
                url =~ URI::MailTo::EMAIL_REGEXP && IncomingEmailFeed.name ||
                RssFeed.name
  end

  def rss_response
    @rss_response ||= Typhoeus.get(
      rss_url,
      timeout: 5,
      headers: request_headers
    )
  end

  def clear_rss_response
    @rss_response = nil
  end

  def rss_entries
    Feedjira.parse(rss_response.body).entries.map do |entry|
      entry_id = entry.respond_to?(:entry_id) && entry.entry_id
      guid = if entry_id.is_a?(String)
               entry_id
             elsif entry_id.respond_to?(:guid)
               # sometimes nested under entry_id
               entry_id.guid
             else
               entry.url
             end
      entry.to_h.merge(guid: guid).symbolize_keys
    end
  end

  private

  def network_error_message(resp)
    "Error fetching feed ##{id}: response code #{resp.code}#{
      resp.return_message.present? ? ", message: #{resp.return_message}" : ''
    }"
  end
end
