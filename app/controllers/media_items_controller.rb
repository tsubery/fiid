class MediaItemsController < ApplicationController
  # Cached videos are served straight from public/media_items/:id/video by the
  # web server; a request only gets here when that file is missing.
  def video
    CacheVideoJob.perform_later(params[:media_item_id])

    response.headers["Retry-After"] = "90"
    render plain: "Gateway Timeout", status: :gateway_timeout
  end
end
