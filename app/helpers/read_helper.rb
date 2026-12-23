module ReadHelper
  READ_ASSETS_DIR = Rails.root.join("public/read-app")
  READ_ICONS_DIR = Rails.root.join("app/views/read/icons")
  # Names the scripts import each other by
  READ_MODULES = {
    "api" => "api.js",
    "article_view" => "article_view.js",
    "extract" => "extract.js",
    "log" => "log.js",
    "outbox" => "outbox.js",
    "reader_controller" => "reader_controller.js",
    "settings_controller" => "settings_controller.js",
    "store" => "store.js",
    "stimulus" => "vendor/stimulus.js",
    "dompurify" => "vendor/purify.es.mjs"
  }.freeze
  READ_OTHER_ASSETS = %w[
    app.js read.css vendor/defuddle.js icon.svg
    vendor/source-serif-4-latin-wght-normal.woff2 vendor/source-serif-4-latin-wght-italic.woff2
  ].freeze

  # The files are served from public/ without the asset pipeline, so the digest
  # in the query is what makes browsers pick up a new version.
  def read_asset_path(name)
    "/read-app/#{name}?v=#{ReadHelper.digest(name)}"
  end

  def read_importmap
    { imports: READ_MODULES.transform_values { |file| read_asset_path(file) } }
  end

  def read_asset_paths
    (READ_MODULES.values + READ_OTHER_ASSETS).map { |file| read_asset_path(file) }
  end

  def read_icon(name, css_class: "size-5")
    svg = READ_ICONS_DIR.join("#{name}.svg").read
    raise "unexpected icon markup in #{name}.svg" unless svg.include?("<svg")

    svg[svg.index("<svg")..].sub("<svg", %(<svg aria-hidden="true")).sub(/class="[^"]*"/, %(class="#{css_class}")).html_safe
  end

  def self.digest(name)
    @digests ||= {}
    return @digests[name] if @digests[name] && Rails.env.production?

    @digests[name] = Digest::SHA256.file(READ_ASSETS_DIR.join(name)).hexdigest.first(12)
  end
end
