# The original web page of an article, as downloaded. The reading app
# (ReadController) extracts the readable part of it in the browser.
#
# Failures are stored too, so an unreachable site isn't retried on every visit.
class ArticlePage < ApplicationRecord
  include CompressedText

  belongs_to :media_item

  validates :url, :fetched_at, presence: true
  # Removed before long, and someone may be waiting for it
  compresses :html, quality: 5

  TIMEOUT = 15
  MAX_BYTES = 5.megabytes
  RETRY_FAILED_AFTER = 1.hour # RETRY_FAILED_MS in public/read-app/article_view.js
  CONCURRENCY = 4
  HTML_CONTENT_TYPE = %r{\A\s*(text/html|application/xhtml\+xml)}i
  # Some sites refuse curl's default user agent
  HEADERS = {
    "User-Agent" => "Mozilla/5.0 (compatible; Fiid/1.0)",
    "Accept" => "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5"
  }.freeze

  scope :of_archived_items, -> { where(media_item_id: MediaItem.where(archived: true).select(:id)) }
  scope :current, -> { where("article_pages.error = '' OR article_pages.fetched_at > ?", RETRY_FAILED_AFTER.ago) }

  def self.current_for(media_item)
    current.find_by(media_item_id: media_item.id)
  end

  # Returns the stored page, downloading it unless there is a current one.
  def self.fetch(media_item)
    raise ArgumentError, "not a saved media item: #{media_item.inspect}" unless media_item.is_a?(MediaItem) && media_item.persisted?

    current_for(media_item) || download(media_item)
  end

  # Downloads the pages that aren't stored, several at a time, in the given order.
  def self.fetch_all(media_items)
    current_ids = current.where(media_item_id: media_items.map(&:id)).pluck(:media_item_id)
    missing = media_items.reject { |item| current_ids.include?(item.id) }
    logger.info("[ArticlePage] #{media_items.size} wanted, #{missing.size} to download")

    hydra = Typhoeus::Hydra.new(max_concurrency: CONCURRENCY)
    missing.each do |item|
      request = request_for(item.url)
      request.on_complete do |response|
        store(item, response)
      rescue => e
        # One bad page must not keep the others from being fetched
        logger.error("[ArticlePage] media item ##{item.id}: #{e.class}: #{e.message}")
      end
      hydra.queue(request)
    end
    hydra.run
  end

  def self.download(media_item)
    store(media_item, request_for(media_item.url).run)
  end

  def self.store(media_item, response)
    html, final_url, error = read_response(response, media_item.url)
    raise "expected either html or an error for #{media_item.url}" if html.present? == error.present?

    # Two processes may download the same page at once; the last one wins.
    upsert(
      { media_item_id: media_item.id, **compressed_html(html), url: final_url, error: error, fetched_at: Time.current },
      unique_by: :media_item_id
    )
    logger.info("[ArticlePage] media item ##{media_item.id} #{media_item.url} -> " \
                "#{error.presence || "#{html.bytesize} bytes from #{final_url}"} in #{response.total_time.to_f.round(1)}s")
    find_by!(media_item_id: media_item.id)
  end

  def self.request_for(url)
    Typhoeus::Request.new(
      url,
      headers: HEADERS,
      timeout: TIMEOUT,
      connecttimeout: 5,
      followlocation: true,
      maxredirs: 5,
      protocols: %i[http https],
      redir_protocols: %i[http https],
      accept_encoding: "gzip, deflate",
      maxfilesize: MAX_BYTES
    )
  end

  # Returns [html, final_url, error]; exactly one of html and error is blank.
  def self.read_response(response, url)
    final_url = response.effective_url.presence || url
    content_type = response.headers.to_h.transform_keys(&:downcase)["content-type"].to_s

    error =
      if response.timed_out? then "timed out after #{TIMEOUT}s"
      elsif response.code.zero? then "could not connect (#{response.return_code})"
      elsif response.code != 200 then "HTTP #{response.code}"
      elsif !content_type.match?(HTML_CONTENT_TYPE) then "not a web page (#{content_type.presence || 'no content type'})"
      elsif response.body.bytesize > MAX_BYTES then "larger than #{MAX_BYTES / 1.megabyte} MB"
      elsif response.body.blank? then "empty page"
      end
    return ["", final_url, error] if error

    [to_utf8(response.body, content_type), final_url, ""]
  end

  def self.to_utf8(body, content_type)
    name = content_type[/charset=["']?([^\s"';]+)/i, 1] ||
           body.byteslice(0, 2048).b[/<meta[^>]+charset=["']?([^\s"'\/>;]+)/i, 1] ||
           "UTF-8"
    encoding = begin
      Encoding.find(name)
    rescue ArgumentError
      logger.warn("[ArticlePage] unknown charset #{name.inspect}, reading as UTF-8")
      Encoding::UTF_8
    end
    # Postgres text can't hold NUL
    body.dup.force_encoding(encoding).encode("UTF-8", invalid: :replace, undef: :replace).scrub.delete("\u0000")
  end

  private_class_method :download, :store, :request_for, :read_response, :to_utf8
end
