ActiveAdmin.register MediaItem do
  permit_params(*(MediaItem.attribute_names(&:to_sym) rescue []), library_ids: [])

  # Stored compressed, so the database can't search it
  remove_filter :description

  scope :all, default: true
  scope :articles, -> { MediaItem.articles }

  controller do
    def scoped_collection
      if action_name == "index"
        super.select(:id, :title, :feed_id, :mime_type, :archived, :created_at)
      else
        super
      end
    end
  end

  index do
    selectable_column
    id_column
    column :title
    column :feed
    column :mime_type
    column :archived
    column :created_at
    actions
  end

  batch_action :archive do |ids|
    batch_action_collection.find(ids).each(&:archive!)
    redirect_to collection_path, notice: "Articles archived"
  end

  form do |f|
    f.actions
    f.input :feed
    f.input :url
    f.input :guid
    f.input :duration_seconds
    f.input :title
    f.input :description
    f.input :author
    f.input :published_at
    f.input :reachable
    f.input :mime_type
    f.input :archived
    f.input :libraries, :as => :select, :input_html => { :multiple => true }
    f.actions
  end

  show do
    attributes_table do
      row :id
      row :feed
      row :title
      row :url
      row :guid
      row :mime_type
      row :author
      row :published_at
      row :duration_seconds
      row :reachable
      row :archived
      row :sent_to
      row :created_at
      row :updated_at
      row :libraries
    end

    if resource.sent_to.present? || resource.html?
      panel "Content" do
        raw %(<iframe srcdoc="#{ERB::Util.html_escape resource.description}" style="width:100%;height:600px;border:none;" sandbox="allow-popups"></iframe>)
      end
    end
  end

  action_item :fetch_details, only: [:show, :edit] do
    link_to "Fetch Details", fetch_details_admin_media_item_path(resource)
  end

  member_action :fetch_details, method: :get do
    resource.update(updated_at: nil, reachable: nil)
    redirect_to admin_media_item_path, notice: "Fetched!"
  end
end
