# Compresses the content of media items that isn't yet (see CompressedText) and
# gives the space that this, or deleting items, frees back to the disk.
#
# Postgres can only cut off empty space at the end of a table. VACUUM FULL gets
# around that by copying the table, which blocks it and takes the space for the
# copy. This job rewrites the rows a few at a time instead: new versions go into
# gaps left by vacuuming, until the end is empty.
#
# It can be interrupted at any time and goes on from there when started again.
class CompactStorageJob < ApplicationJob
  queue_as :storage

  BATCH_SIZE = 100
  # Content is stored in chunks of 2 kB, which takes a bit more than its size
  ACCEPTED_OVERHEAD = 1.12
  LOCK_ID = 7_201_226 # Any number that nothing else in this database uses

  # Smaller content is stored in the row itself
  STORED_APART = "pg_column_size(description_br) > 2000".freeze

  Status = Struct.new(:running, :table_bytes, :content_bytes, :uncompressed)

  class << self
    def status
      running = select_value("SELECT COUNT(*) FROM pg_locks WHERE locktype = 'advisory' AND objid = #{LOCK_ID} AND granted " \
                             "AND database = (SELECT oid FROM pg_database WHERE datname = current_database())").positive?
      Status.new(running, table_bytes, content_bytes, MediaItem.where.not(description: "").count)
    end

    def table_bytes
      select_value("SELECT pg_total_relation_size('media_items')")
    end

    def content_bytes
      select_value("SELECT COALESCE(SUM(pg_column_size(description) + COALESCE(pg_column_size(description_br), 0)), 0)::bigint FROM media_items")
    end

    def select_value(sql)
      Integer(MediaItem.connection.select_value(sql))
    end
  end

  def perform
    # The lock belongs to the connection
    MediaItem.with_connection do |connection|
      unless connection.select_value("SELECT pg_try_advisory_lock(#{LOCK_ID})")
        logger.info("[CompactStorage] already running")
        next
      end

      begin
        started = Time.current
        before = self.class.table_bytes
        vacuum
        compress
        shrink
        logger.info("[CompactStorage] done: #{before} -> #{self.class.table_bytes} bytes in #{(Time.current - started).round}s")
      ensure
        connection.select_value("SELECT pg_advisory_unlock(#{LOCK_ID})")
      end
    end
  end

  private

  # Oldest first, so that the content gathers at the start of the table
  def compress
    remaining = MediaItem.where.not(description: "")
    logger.info("[CompactStorage] #{remaining.count} items to compress")
    remaining.in_batches(of: BATCH_SIZE) do |batch|
      batch.ids.each do |id|
        MediaItem.transaction do
          item = MediaItem.lock.find_by(id: id)
          next if item.nil? || item[:description].empty?

          # Not update!: the podcast is ordered by updated_at
          item.update_columns(MediaItem.compressed_description(item[:description]))
        end
      end
      vacuum
    end
  end

  # Newest first: those are at the end of the table, unless they were just
  # compressed. Moves each row once at most.
  def shrink
    MediaItem.where(STORED_APART).in_batches(of: BATCH_SIZE, order: :desc) do |batch|
      break if compact?

      batch.update_all("description_br = description_br || ''::bytea")
      vacuum
    end
  end

  def compact?
    stored = self.class.select_value(<<~SQL)
      SELECT pg_total_relation_size(reltoastrelid) FROM pg_class WHERE oid = 'media_items'::regclass
    SQL
    needed = self.class.select_value("SELECT COALESCE(SUM(pg_column_size(description_br)), 0)::bigint FROM media_items WHERE #{STORED_APART}")
    logger.info("[CompactStorage] #{needed} bytes of content in #{stored} bytes")
    stored <= needed * ACCEPTED_OVERHEAD
  end

  def vacuum
    MediaItem.connection.execute("VACUUM media_items")
    logger.info("[CompactStorage] the table takes #{self.class.table_bytes} bytes")
  end
end
