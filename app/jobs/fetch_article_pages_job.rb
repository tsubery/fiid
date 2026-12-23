# Downloads article pages ahead of time, so the reading app opens them at once.
class FetchArticlePagesJob < ApplicationJob
  queue_as :articles

  def perform(media_item_ids)
    raise ArgumentError, "expected ids, got #{media_item_ids.inspect}" unless media_item_ids.is_a?(Array)

    expired = ArticlePage.of_archived_items.delete_all
    logger.info("[FetchArticlePagesJob] #{media_item_ids.size} to fetch, removed #{expired} pages of archived items")

    # In the order of the list: what is read first is downloaded first
    items = MediaItem.unarchived.where(id: media_item_ids).index_by(&:id)
    ArticlePage.fetch_all(items.values_at(*media_item_ids).compact)
  end
end
