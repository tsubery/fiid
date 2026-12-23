# The reading app at /read. It runs next to the older ActiveAdmin page
# (/admin/reading_list) on the same data; the two don't depend on each other,
# except that adding a URL uses that page's add_url endpoint.
class ReadController < ApplicationController
  PAGE_SIZE = 50

  # Neither shows anything private, and browsers fetch them without a session
  before_action :require_admin, except: %i[service_worker manifest]
  # Rails would refuse to serve a script to a plain GET
  skip_forgery_protection only: :service_worker
  # Opening an article shouldn't also look for feeds to refresh
  skip_after_action :sync_feeds, except: %i[index articles]
  before_action :use_csp_nonce, only: :index

  # Articles are untrusted HTML. They are sanitized in the browser, and this
  # keeps scripts from running should anything get through. Frames showing
  # emails inherit it, hence the inline styles and remote images and fonts.
  content_security_policy only: :index do |policy|
    policy.default_src :none
    policy.script_src :self
    policy.style_src :self, :unsafe_inline
    policy.img_src "*", :data, :blob
    policy.media_src :https, :data
    policy.font_src :self, :https, :data
    policy.connect_src :self
    policy.worker_src :self
    policy.manifest_src :self
    policy.frame_src :self
    policy.frame_ancestors :self
    policy.base_uri :self
    policy.form_action :self
  end

  def index
    render :index, layout: false
  end

  def service_worker
    # Lets a script under /read/ control /read itself
    response.headers["Service-Worker-Allowed"] = "/read"
    response.headers["Cache-Control"] = "no-cache"
    render "read/service_worker", formats: :js, layout: false
  end

  def manifest
    render "read/manifest", formats: :json, layout: false, content_type: "application/manifest+json"
  end

  def articles
    offset = [params[:offset].to_i, 0].max
    items = reading_list.offset(offset).limit(PAGE_SIZE + 1).includes(:feed).to_a
    has_more = items.size > PAGE_SIZE
    items = items.first(PAGE_SIZE)
    prefetch_pages(items)

    logger.info("[Read] listing #{items.size} articles from offset #{offset}, more: #{has_more}")
    render json: {
      articles: items.map { |item| article_json(item) },
      has_more: has_more,
      total: reading_list.count,
      scrape_feeds: offset.zero? ? scrape_feeds : []
    }
  end

  # kind: "document" - a complete HTML document to show as it is (emails)
  #       "page"     - the original web page, to extract the article from
  #       "pending"  - not downloaded yet; only in answer to ?prefetch
  def content
    item = MediaItem.articles.find(params[:id])
    response.headers["Cache-Control"] = "private, no-store"
    return render json: { kind: "document", html: item.description } if stored_document?(item)

    page = params[:prefetch] ? ArticlePage.current_for(item) : ArticlePage.fetch(item)
    if page.nil?
      # The list already queued it; don't keep a request waiting on another site
      return render json: { kind: "pending" }, status: :accepted
    end

    render json: { kind: "page", html: page.html, url: page.url, error: page.error, summary: item.description }
  end

  def archive
    set_archived(true)
  end

  def unarchive
    set_archived(false)
  end

  private

  def reading_list
    library = ReadingLibrary.first
    items = MediaItem.articles.unarchived
      .where(id: LibrariesMediaItem.where(library_id: library.id).select(:media_item_id))
      .joins(:feed)
      .order("feeds.priority ASC, media_items.created_at DESC, media_items.id DESC")
    days = params[:days].to_i
    days.positive? ? items.where("media_items.created_at >= ?", days.days.ago) : items
  end

  def article_json(item)
    {
      id: item.id,
      title: item.title.delete_prefix("#{item.feed.title} - ").presence || "Untitled",
      feed_id: item.feed_id,
      source: item.feed.title.presence || item.author,
      author: item.author,
      date: item.published_at || item.created_at,
      url: item.url,
      email: item.sent_to.present?
    }
  end

  # Emails, and items like podcast show notes whose URL is our own admin page
  def stored_document?(item)
    item.sent_to.present? || own_url?(item.url)
  end

  def own_url?(url)
    host = URI.parse(url).host.to_s
    own = ENV.fetch("HOSTNAME").split(":").first
    host == own || host.end_with?(".#{own}")
  rescue URI::InvalidURIError
    false
  end

  def prefetch_pages(items)
    ids = items.reject { |item| stored_document?(item) }.map(&:id)
    ids -= ArticlePage.current.where(media_item_id: ids).pluck(:media_item_id)
    FetchArticlePagesJob.perform_later(ids) if ids.any?
  end

  def scrape_feeds
    BrowserFetchedWebScrapeFeed
      .where(id: FeedsLibrary.select(:feed_id))
      .where("last_sync IS NULL OR last_sync < ?", 8.hours.ago)
      .pluck(:url)
  end

  def set_archived(archived)
    item = MediaItem.articles.find(params[:id])
    # Not archive!: saving runs the callbacks that download the article's
    # images again, and fails for items that are no longer valid.
    item.update_columns(archived: archived)
    logger.info("[Read] media item ##{item.id} archived: #{archived}")
    head :no_content
  end

  def use_csp_nonce
    # Only for the inline import map
    request.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
    request.content_security_policy_nonce_directives = %w[script-src]
  end
end
