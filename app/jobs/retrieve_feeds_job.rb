class RetrieveFeedsJob < ApplicationJob
  queue_as :default

  # Attributes a feed changes in memory while fetching (see #recent_media_items
  # in the feed classes). They are saved only once every new item is stored:
  # saving a new etag early would make the next sync skip the same content,
  # losing whatever failed to save.
  FETCH_STATE_ATTRIBUTES = %w[etag last_modified].freeze

  def perform(feed_ids)
    feed_ids = Array(feed_ids)
    logger.info("RetrieveFeedsJob: refreshing #{feed_ids.size} feed(s) #{feed_ids.inspect}")
    Feed.where(id: feed_ids).find_each do |feed|
      refresh_feed(feed)
    end
  end

  def refresh_feed(feed)
    raise ArgumentError, "expected a Feed, got #{feed.inspect}" unless feed.is_a?(Feed)

    feed.with_lock do
      start_time = Time.zone.now
      first_sync = feed.last_sync.nil?
      item_count = first_sync ? feed.historical_item_count : Float::INFINITY
      since = feed.last_sync && feed.last_sync - 1.hour
      logger.info("Feed ##{feed.id} (#{feed.type}): fetching, first_sync=#{first_sync} since=#{since.inspect}")

      recent_media_items = feed.recent_media_items(since: since)
      if recent_media_items.is_a?(String)
        logger.error("Feed ##{feed.id}: #{recent_media_items}")
        finish_sync(feed, fetch_error_message: recent_media_items)
        next
      end
      unless recent_media_items.respond_to?(:reject)
        raise TypeError, "Feed ##{feed.id} returned #{recent_media_items.class}, expected an Array of MediaItems or an error String"
      end

      new_media_items = recent_media_items.reject(&:persisted?)
      logger.info("Feed ##{feed.id}: #{recent_media_items.size} item(s) fetched, #{new_media_items.size} new")

      failures = []
      new_media_items.each do |new_media_item|
        error = save_new_media_item(feed, new_media_item, add_to_libraries: item_count.positive?)
        if error
          failures << error
        else
          item_count -= 1
        end
      end

      if failures.empty?
        fetch_state = feed.slice(*FETCH_STATE_ATTRIBUTES).symbolize_keys
        finish_sync(feed, **fetch_state, last_sync: start_time, fetch_error_message: '')
        logger.info("Feed ##{feed.id}: synced, #{fetch_state.inspect}")
      else
        # The previous etag stays, so the next sync sees the content as changed
        # and retries the items that failed. Items saved now are found by guid
        # then and are not added twice.
        message = "Feed ##{feed.id}: #{failures.size} of #{new_media_items.size} new item(s) " \
                  "failed to save and will be retried on the next sync: #{failures.join('; ')}"
        logger.error(message)
        finish_sync(feed, last_sync: start_time, fetch_error_message: message.truncate(10_000))
      end
    end
  rescue => e
    raise unless feed.is_a?(Feed)

    logger.error("Feed ##{feed.id}: sync failed with #{e.inspect}\n#{e.backtrace&.first(10)&.join("\n")}")
    # with_lock rolled back the database; the reload in finish_sync also drops
    # the new etag still held in memory, so it is not saved with the error.
    finish_sync(feed, fetch_error_message: e.inspect)
  end

  def self.enqueue_all
    ids = Feed
          .where("last_sync IS NULL or last_sync < ?", rand(15..30).minutes.ago)
          .pollable
          .joins(:libraries) # Do not bother if the feed doesn't have libraries
          .distinct
          .pluck(:id)
    perform_later(ids.uniq)
  end

  private

  # Saves the outcome of a sync from a freshly loaded feed. The reload matters:
  # items built with feed.media_items.new stay in the association, and saving
  # the feed would validate them, so one invalid item would make the feed
  # itself fail to save. Attributes to keep (the new etag on success) are
  # passed in explicitly.
  def finish_sync(feed, **attributes)
    feed.reload.update!(attributes)
  end

  # Saves one item and adds it to the feed's libraries inside a savepoint, so a
  # failure (an invalid item or a database error) undoes only this item and
  # leaves the surrounding feed transaction usable for the others.
  # Returns nil on success, or a description of the failure.
  def save_new_media_item(feed, media_item, add_to_libraries:)
    saved = false
    ActiveRecord::Base.transaction(requires_new: true) do
      saved = media_item.save
      raise ActiveRecord::Rollback unless saved

      if add_to_libraries
        feed.libraries.each { |library| library.add_media_item(media_item) }
      end
    end

    if saved
      logger.info("Feed ##{feed.id}: saved media item ##{media_item.id} #{media_item.guid.inspect}#{' (added to libraries)' if add_to_libraries}")
      nil
    else
      "#{media_item.guid.inspect}: #{media_item.errors.full_messages.to_sentence}"
    end
  rescue ActiveRecord::ActiveRecordError => e
    "#{media_item.guid.inspect}: #{e.class}: #{e.message}"
  end
end
