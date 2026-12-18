class CacheVideoJob < ApplicationJob
  queue_as :videos

  CACHE_RETENTION = 2.days

  def perform(media_item_id)
    video = MediaItem.find_by(id: media_item_id)
    unless video
      logger.warn("CacheVideoJob: media item ##{media_item_id} no longer exists")
      return
    end

    # No row lock: holding one would pin a DB connection and block other writes
    # to this item for the whole download. cache_video guards against duplicate
    # downloads with a file lock instead.
    video.cache_video

    expire_cached_videos
  end

  private

  def expire_cached_videos
    cutoff = Time.now - CACHE_RETENTION
    Dir.glob("public/media_items/*/video").each do |path|
      next unless File.stat(path).atime < cutoff

      logger.info("CacheVideoJob: removing #{path}, last read before #{cutoff}")
      File.unlink(path)
    end
  end
end
