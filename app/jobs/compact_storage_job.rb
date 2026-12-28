# Compresses the content of media items and article pages that isn't yet (see
# CompressedText) and gives the space that this, or deleting items, frees back to the disk.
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
  STORED_APART_BYTES = 2000

  # One table and its compressed column
  Target = Struct.new(:model, :column) do
    delegate :table_name, to: :model

    def binary
      "#{column}_br"
    end

    def uncompressed
      model.where.not(column => "")
    end

    def stored_apart
      model.where("pg_column_size(#{binary}) > #{STORED_APART_BYTES}")
    end

    def table_bytes
      select_value("SELECT pg_total_relation_size('#{table_name}')")
    end

    def content_bytes
      select_value("SELECT COALESCE(SUM(pg_column_size(#{column}) + COALESCE(pg_column_size(#{binary}), 0)), 0)::bigint FROM #{table_name}")
    end

    def compact?
      stored = select_value("SELECT pg_total_relation_size(reltoastrelid) FROM pg_class WHERE oid = '#{table_name}'::regclass")
      needed = stored_apart.pick(Arel.sql("COALESCE(SUM(pg_column_size(#{binary})), 0)::bigint"))
      Rails.logger.info("[CompactStorage] #{table_name}: #{needed} bytes of content in #{stored} bytes")
      stored <= needed * ACCEPTED_OVERHEAD
    end

    def select_value(sql)
      Integer(model.connection.select_value(sql))
    end
  end

  # Names, as classes are reloaded in development
  TARGETS = { "MediaItem" => :description, "ArticlePage" => :html }.freeze

  Status = Struct.new(:running, :table_bytes, :content_bytes, :uncompressed)

  class << self
    def status
      running = MediaItem.connection.select_value("SELECT COUNT(*) FROM pg_locks WHERE locktype = 'advisory' AND objid = #{LOCK_ID} AND granted " \
                             "AND database = (SELECT oid FROM pg_database WHERE datname = current_database())").positive?
      Status.new(running, targets.sum(&:table_bytes), targets.sum(&:content_bytes), targets.sum { |target| target.uncompressed.count })
    end

    def targets
      TARGETS.map { |name, column| Target.new(name.constantize, column) }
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
        self.class.targets.each { |target| compact(target) }
      ensure
        connection.select_value("SELECT pg_advisory_unlock(#{LOCK_ID})")
      end
    end
  end

  private

  def compact(target)
    started = Time.current
    before = target.table_bytes
    vacuum(target)
    compress(target)
    shrink(target)
    logger.info("[CompactStorage] #{target.table_name}: done, #{before} -> #{target.table_bytes} bytes in #{(Time.current - started).round}s")
  end

  # Oldest first, so that the content gathers at the start of the table
  def compress(target)
    logger.info("[CompactStorage] #{target.table_name}: #{target.uncompressed.count} rows to compress")
    target.uncompressed.in_batches(of: BATCH_SIZE) do |batch|
      batch.ids.each do |id|
        target.model.transaction do
          row = target.model.lock.find_by(id: id)
          next if row.nil? || row[target.column].empty?

          # Not update!: the podcast is ordered by updated_at
          row.update_columns(target.model.public_send(:"compressed_#{target.column}", row[target.column]))
        end
      end
      vacuum(target)
    end
  end

  # Newest first: those are at the end of the table, unless they were just
  # compressed. Moves each row once at most.
  def shrink(target)
    target.stored_apart.in_batches(of: BATCH_SIZE, order: :desc) do |batch|
      break if target.compact?

      batch.update_all("#{target.binary} = #{target.binary} || ''::bytea")
      vacuum(target)
    end
  end

  def vacuum(target)
    target.model.connection.execute("VACUUM #{target.table_name}")
    logger.info("[CompactStorage] #{target.table_name}: the table takes #{target.table_bytes} bytes")
  end
end
