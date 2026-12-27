# Finds and deletes old emails by feed and year (admin tab "Cleanup"). Emails
# only: items of other feeds would come back as new with the next sync if the
# feed still lists them, see RetrieveFeedsJob.
class EmailCleanup
  Group = Struct.new(:feed_id, :feed_title, :year, :items, :unread, :bytes) do
    def key
      "#{feed_id}-#{year}"
    end
  end

  KEY_FORMAT = /\A(\d+)-(\d{4})\z/
  # The year an email arrived, in UTC like the column
  YEAR = "EXTRACT(YEAR FROM media_items.created_at)::int".freeze
  # As stored, i.e. compressed. Doesn't read the contents.
  BYTES = %w[media_items.description media_items.description_br article_pages.html article_pages.html_br]
    .map { |column| "COALESCE(pg_column_size(#{column}), 0)" }.join(" + ").freeze

  class << self
    # Largest first
    def groups
      unread = MediaItem.unarchived.in_a_library.select(:id).to_sql
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      rows = emails.joins(:feed).joins("LEFT JOIN article_pages ON article_pages.media_item_id = media_items.id")
        .group("feeds.id", Arel.sql(YEAR))
        .order(Arel.sql("SUM(#{BYTES}) DESC, feeds.id, #{YEAR}"))
        .pluck("feeds.id", "feeds.title", *[YEAR, "COUNT(*)", "COUNT(*) FILTER (WHERE media_items.id IN (#{unread}))", "SUM(#{BYTES})::bigint"].map { |sql| Arel.sql(sql) })
      seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      Rails.logger.info("[EmailCleanup] #{rows.size} groups, #{rows.sum(&:last)} bytes, listed in #{seconds.round(2)}s")
      rows.map { |row| Group.new(*row) }
    end

    # Deletes the groups with these keys, except for emails that arrived after
    # the one with last_id. Returns how many were deleted.
    def delete(keys, last_id:)
      raise ArgumentError, "expected the id of an email, got #{last_id.inspect}" unless last_id.is_a?(Integer) && last_id.positive?

      # All are checked before anything is deleted
      groups = keys.map do |key|
        match = KEY_FORMAT.match(key) or raise ArgumentError, "expected <feed id>-<year>, got #{key.inspect}"
        match.captures.map(&:to_i)
      end

      # Each on its own, so that an interrupted request keeps its progress. The
      # database deletes library memberships and article pages along with them.
      groups.uniq.sum do |feed_id, year|
        deleted = emails.where(feed_id: feed_id, id: ..last_id).where("#{YEAR} = ?", year).delete_all
        Rails.logger.info("[EmailCleanup] deleted #{deleted} emails of #{year} from feed ##{feed_id}")
        deleted
      end
    end

    private

    def emails
      MediaItem.where(feed_id: IncomingEmailFeed.select(:id))
    end
  end
end
