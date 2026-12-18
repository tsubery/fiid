class MediaItem < ApplicationRecord
  validates :guid, uniqueness: { scope: :feed_id }
  validates :url, url: { schemes: %w[http https] }
  validates :url, format: /\A[^']+\z/
  validates :feed, presence: true

  belongs_to :feed
  has_and_belongs_to_many :libraries

  before_validation :fill_missing_details
  after_save :replace_temporary_url
  before_save :widen_substack_email
  before_save :widen_bloomberg_email
  before_save :embed_images_and_resolve_links
  before_save :strip_tracking_params
  # after_save :cache_article

  TEMPORARY_URL = "https://temporary.local".freeze
  VIDEO_MIME_TYPE = "video/mp4"
  AUDIO_MIME_TYPE = "audio/mp4"
  HTML_MIME_TYPE = "text/html"

  UNFINISHED_LIVE_STATUSES = %w[is_live is_upcoming post_live].freeze
  LIVE_STATUS_LABELS = {
    "is_live" => "[LIVE]",
    "is_upcoming" => "[UPCOMING]",
    "post_live" => "[PROCESSING]"
  }.freeze
  WAS_LIVE_COOLDOWN = 30.minutes
  MISSING_DURATION_THRESHOLD = 5
  # SIGTERM after DOWNLOAD_TIMEOUT; SIGKILL if still running DOWNLOAD_KILL_GRACE
  # after that, so a download is stopped within 31 minutes at most.
  DOWNLOAD_TIMEOUT = 30.minutes
  DOWNLOAD_KILL_GRACE = 1.minute
  EMAIL_WIDE_LAYOUT_PX = 950

  TRACKING_PARAM_PATTERNS = [
    /\Autm_/i,         # Google Analytics — utm_source, utm_medium, utm_campaign, ...
    /\Asi\z/i,         # YouTube share id
    /\Afbclid\z/i,     # Facebook click id
    /\Agclid\z/i,      # Google ads click id
    /\Agbraid\z/i,     # Google ads (iOS app)
    /\Awbraid\z/i,     # Google ads (web)
    /\Amc_(cid|eid)\z/i, # Mailchimp
    /\A_hsenc\z/i,     # HubSpot
    /\A_hsmi\z/i,      # HubSpot
    /\AhsCtaTracking\z/i, # HubSpot
    /\Aigshid\z/i,     # Instagram share id
    /\Ayclid\z/i,      # Yandex
    /\Amsclkid\z/i,    # Microsoft ads
  ].freeze

  scope :articles, -> { where(mime_type: HTML_MIME_TYPE) }
  scope :unarchived, -> { where(archived: false) }
  # "In any library" is a semi-join, not a join on libraries: a join returns an
  # item once per library it belongs to, which breaks counts and pagination.
  scope :in_a_library, -> { where(id: LibrariesMediaItem.select(:media_item_id)) }
  scope :reading_list, -> { articles.unarchived.in_a_library.joins(:feed).order("feeds.priority ASC, media_items.created_at DESC") }

  def self.temporary_url
    [TEMPORARY_URL, SecureRandom.hex].join('/') # Must be unique
  end

  def replace_temporary_url
    return unless url.starts_with?(TEMPORARY_URL)

    update!(url: article_url)
  end

  def article_url
    Rails.application.routes.url_helpers.admin_media_item_url(self)
  end

  def has_all_details?
    [(reachable == true), title, description, duration_seconds].all?(&:present?)
  end

  def self.video_url?(url)
    %r{\Ahttps://(m\.|www\.)?(youtube|vimeo)\.com/} =~ url || %r{\Ahttps://youtu\.be/} =~ url
  end

  def fill_missing_details
    return if has_all_details?
    return if reachable == false # nil means unknown

    # Tried in the last hour
    return if updated_at && updated_at != created_at && (Time.now - updated_at) < 1.hour

    # Exponential backoff
    return if updated_at && created_at && updated_at != created_at && Time.now < (created_at + (updated_at - created_at)*1.2)

    self.updated_at = Time.now
    if guid.nil?
      self.guid = url
    end

    if self.class.video_url?(self.url)
      self.mime_type = VIDEO_MIME_TYPE
    end

    if video?
      begin
        info = Youtube::Video.new(url).get_information
      rescue ArgumentError => e
        # No valid YouTube id (or a vimeo link): yt-dlp is never run for it,
        # and reachable == false stops later attempts.
        Rails.logger.warn("MediaItem ##{id.inspect}: not fetching details for #{url.inspect}: #{e.message}")
        info = nil
        self.reachable = false
      end

      if info.present?

        if info["id"] && info['extractor'] == 'youtube'
          video = Youtube::Video.from_id(info["id"])
          self.guid = video.guid
          self.url =  video.url
        end

        live_status = info["live_status"]
        unfinished_live = UNFINISHED_LIVE_STATUSES.include?(live_status)
        release_ts = info["release_timestamp"]
        too_fresh = live_status == "was_live" && release_ts &&
                    Time.now.to_i < release_ts.to_i + info["duration"].to_i + WAS_LIVE_COOLDOWN.to_i

        self.reachable = info["id"].present? && !unfinished_live && !too_fresh || nil
        self.author = info["uploader"] || ''
        self.title = [LIVE_STATUS_LABELS[live_status], feed&.title, info["title"]].select(&:present?).join(" - ")
        self.published_at = info["upload_date"] && Date.parse(info["upload_date"])
        self.description = "Original Video: #{url}\nPublished At: #{published_at}\n #{info["description"]}"
        self.duration_seconds = info["duration"]
        self.thumbnail_url = info["thumbnails"]&.last&.fetch("url", "") || ''
      end
      if changed?
        save!
        CacheVideoJob.perform_later(self.id) if reachable
      end
    end
  end

  def video?
    mime_type == VIDEO_MIME_TYPE
  end

  def article?
    mime_type == HTML_MIME_TYPE
  end

  def archive!
    update!(archived: true)
  end

  def unarchive!
    update!(archived: false)
  end

  def html?
    description && description =~ /\A[^<]*<(!DOCTYPE )?html/mi
  end

  def widen_substack_email
    return unless html?

    doc = Nokogiri::HTML(description)
    td = doc.at_css('td.content[width="550"]')
    div = doc.css('div').find { |d| d['style']&.match?(/max-width:\s*550px/) }
    return unless td && div

    td['width'] = EMAIL_WIDE_LAYOUT_PX.to_s
    div['style'] = div['style'].sub(/max-width:\s*550px/, "max-width: #{EMAIL_WIDE_LAYOUT_PX}px")

    self.description = doc.to_html
  end

  def widen_bloomberg_email
    return unless html?

    doc = Nokogiri::HTML(description)
    wrapper = doc.at_css('table#wrapper')
    return unless wrapper && wrapper['style']&.match?(/max-width:\s*550px/)

    wrapper['style'] = wrapper['style'].sub(/max-width:\s*550px/, "max-width: #{EMAIL_WIDE_LAYOUT_PX}px")

    self.description = doc.to_html
  end

  def self.strip_tracking_params(url)
    return url if url.blank?
    uri = URI.parse(url)
    return url if uri.query.blank?
    params = URI.decode_www_form(uri.query).reject do |key, _|
      TRACKING_PARAM_PATTERNS.any? { |p| key.match?(p) }
    end
    uri.query = params.empty? ? nil : URI.encode_www_form(params)
    uri.to_s
  rescue URI::InvalidURIError
    url
  end

  def strip_tracking_params
    self.url = self.class.strip_tracking_params(url)
    return unless html?

    doc = Nokogiri::HTML(description)
    changed = false
    doc.css('a[href]').each do |link|
      cleaned = self.class.strip_tracking_params(link['href'])
      if cleaned != link['href']
        link['href'] = cleaned
        changed = true
      end
    end
    self.description = doc.to_html if changed
  end

  def embed_images_and_resolve_links
    return unless html?

    doc = Nokogiri::HTML(description)

    embedded_images = 0
    resolved_links = 0

    doc.css('img').each do |image|
      next if image.key?('data-skip-embed')

      image_url = image['src']
      next unless image_url =~ %r{\Ahttps?://}

      resp = Typhoeus.get(image_url, timeout: 5)
      content_type = resp.headers.transform_keys(&:downcase)["content-type"]
      next unless content_type && resp.code == 200

      image['original_src'] = image_url
      image['src'] = "data:#{content_type};base64, #{Base64.encode64(resp.body)}"
      embedded_images += 1
    end

    doc.css('a').each do |link|
      link_url = link['href']
      uri = URI.parse(link_url) rescue nil
      next unless uri
      next unless uri.host == "substack.com" && uri.path =~ %r{\A/redirect/}

      uri.query = '' # Avoid tracking parameters

      resp = Typhoeus.head(uri.to_s, timeout: 5)
      redirect_url = resp.headers.transform_keys(&:downcase)["location"]
      next unless redirect_url && redirect_url != link_url

      link['original_href'] = link_url
      link['href'] = redirect_url
      resolved_links += 1
    end

    if (embedded_images + resolved_links).positive?
      self.description = doc.to_html
    end
  end

  # def cache_article
  #   return unless html?

  #   dir = "public/media_items/#{id}"
  #   FileUtils.mkdir_p(dir)
  #   html = ApplicationController.render(
  #     template: 'media_items/article',
  #     assigns: { media_item: self },
  #     layout: false
  #   )
  #   Zlib::GzipWriter.open("#{dir}/article.html.gz") do |gz|
  #     gz.write html
  #   end
  # end

  def cache_video
    return unless video?
    return unless reachable
    return if video_cached?

    # Each app process (Passenger runs several) has its own videos queue, so two
    # can be asked for the same item at once; they would share the staging dir.
    # flock is released when its holder exits, so a crash can't leave it stuck.
    cache_dir = File.dirname(video_cache_file_path)
    FileUtils.mkdir_p(cache_dir)
    File.open(File.join(cache_dir, ".download.lock"), File::RDWR | File::CREAT) do |lock|
      return unless lock.flock(File::LOCK_EX | File::LOCK_NB)
      # Another process may have finished between the check above and the lock.
      return if video_cached?

      download_into_cache
    end
    # The download can take many minutes and nothing locks the row, so pick up
    # title/duration changes made meanwhile before deriving the title from them.
    reload
    flag_missing_duration!
  end

  # Download into a staging dir and move into place only on success, so
  # video_cached? never sees a partial file (mid-download, timed out or
  # failed). Same basename as the cache path, so dl.sh sees an equivalent
  # output path; removing the dir also clears any intermediates it leaves.
  def download_into_cache
    staging_dir = File.join(File.dirname(video_cache_file_path), "partial")
    staging_path = File.join(staging_dir, File.basename(video_cache_file_path))
    FileUtils.rm_rf(staging_dir) # left over if the process died mid-download
    FileUtils.mkdir_p(staging_dir)

    if run_download(staging_path) && File.exist?(staging_path)
      File.rename(staging_path, video_cache_file_path)
    end
    FileUtils.rm_rf(staging_dir)
  end

  # Returns true only if dl.sh exited 0 within DOWNLOAD_TIMEOUT. A hung
  # download would otherwise block every later download on the videos queue.
  # Timed in Ruby rather than with timeout(1): uutils' timeout (Ubuntu 25.10+)
  # reports a different exit status than GNU's when --kill-after fires.
  def run_download(output_path)
    # Own process group, so signalling -pid also reaches yt-dlp/ffmpeg children.
    pid = Process.spawn("/home/ubuntu/dl.sh", url, output_path, pgroup: true)
    waiter = Process.detach(pid)
    return waiter.value.success? if waiter.join(DOWNLOAD_TIMEOUT.to_i)

    Rails.logger.error("Download of media item ##{id} timed out after #{DOWNLOAD_TIMEOUT.inspect}")
    signal_process_group("TERM", pid)
    unless waiter.join(DOWNLOAD_KILL_GRACE.to_i)
      signal_process_group("KILL", pid)
      waiter.join
    end
    false
  end

  def signal_process_group(signal, pid)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH
    # Exited between the timeout and the signal.
  end

  def flag_missing_duration!
    return unless video_cached? && duration_seconds.to_i > 0

    actual = probe_cached_duration
    return if actual.zero?

    missing = duration_seconds - actual.round
    return if missing <= MISSING_DURATION_THRESHOLD

    prefix = "[#{missing}s missing]"
    return if title.to_s.start_with?(prefix)
    update!(title: "#{prefix} #{title}")
  end

  def probe_cached_duration
    `ffprobe -v error -show_entries format=duration -of csv=p=0 #{video_cache_file_path.shellescape}`.strip.to_f
  end

  def video_cached?
    video? && File.exist?(video_cache_file_path)
  end

  def video_cache_file_path
    "public/media_items/#{id}/video"
  end
end
