ActiveAdmin.register_page "Cleanup" do
  menu priority: 9, label: "Cleanup"

  content title: "Email cleanup" do
    # Read first: emails that arrive from here on are neither shown nor deleted
    last_id = MediaItem.maximum(:id)
    render partial: "admin/cleanup/storage", locals: { storage: CompactStorageJob.status }
    render partial: "admin/cleanup/groups", locals: { groups: EmailCleanup.groups, last_id: last_id }
  end

  page_action :compact, method: :post do
    CompactStorageJob.perform_later
    redirect_to admin_cleanup_path, notice: "Started. Reload this page to see how far it is."
  end

  page_action :delete, method: :post do
    keys = Array(params[:groups]).compact_blank
    if keys.empty?
      redirect_to admin_cleanup_path, alert: "Nothing was selected"
    else
      deleted = EmailCleanup.delete(keys, last_id: Integer(params.require(:last_id)))
      CompactStorageJob.perform_later if deleted.positive?
      redirect_to admin_cleanup_path, notice: "Deleted #{helpers.pluralize(helpers.number_with_delimiter(deleted), 'email')}"
    end
  rescue ArgumentError => e
    logger.error("[EmailCleanup] refused: #{e.message}")
    redirect_to admin_cleanup_path, alert: "Nothing was deleted: #{e.message}"
  end
end
