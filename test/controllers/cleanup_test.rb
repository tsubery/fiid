require "test_helper"

class CleanupTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    authenticate
    @feed = feeds(:newsletter)
    @old = email(@feed, 2021, "a" * 10)
    @other_year = email(@feed, 2022, SecureRandom.hex(3000))
    @spam = email(feeds(:spam), 2021, SecureRandom.hex(1000))
  end

  def email(feed, year, content, at: Time.utc(year, 6, 1))
    @count = @count.to_i + 1
    item = feed.media_items.create!(guid: "email-#{@count}", url: "https://example.com/#{@count}", title: "Email", description: content, mime_type: "text/html")
    item.update_columns(created_at: at)
    item
  end

  def groups
    EmailCleanup.groups.to_h { |group| [[group.feed_id, group.year], group] }
  end

  def delete_groups(*keys, last_id: MediaItem.maximum(:id))
    post "/admin/cleanup/delete", params: { groups: keys, last_id: last_id }
    assert_redirected_to "/admin/cleanup"
    follow_redirect!
    assert_response :success
  end

  test "lists emails by feed and year, largest first" do
    assert_equal [@other_year, @spam, @old].map { |item| [item.feed_id, item.created_at.year] },
                 groups.keys.select { |feed_id, _| [@feed.id, feeds(:spam).id].include?(feed_id) }
    assert_not_includes groups.keys.map(&:first), feeds(:one).id, "not an email feed"

    get "/admin/cleanup"
    assert_response :success
    assert_select "input[name='groups[]'][value='#{@feed.id}-2022']", 1
    assert_select "#tabs a", text: "Cleanup"
    # ActiveAdmin names the tabs, too; the script would find the wrong element
    ids = css_select("[id]").map { |element| element["id"] }
    assert_empty ids.tally.select { |_, count| count > 1 }
  end

  test "counts, sizes and what is still in the reading list" do
    in_two_libraries, archived = Array.new(2) { email(@feed, 2020, SecureRandom.hex(100)) }
    [in_two_libraries, archived].each { |item| Library.first(2).each { |library| library.add_media_item(item) } }
    archived.archive!
    before = groups[[@feed.id, 2020]]
    assert_equal [2, 1], [before.items, before.unread]
    assert_operator before.bytes, :>=, 200 # as compressed

    ArticlePage.create!(media_item: archived, html: SecureRandom.hex(1000), url: "https://example.com", fetched_at: Time.current)
    after = groups[[@feed.id, 2020]]
    assert_equal 2, after.items
    assert_operator after.bytes, :>=, before.bytes + 1000
  end

  test "deletes the selected groups and nothing else" do
    Library.first.add_media_item(@old)
    ArticlePage.create!(media_item: @old, html: "page", url: "https://example.com", fetched_at: Time.current)
    new_year = email(@feed, 2022, "x", at: Time.utc(2022, 1, 1))
    new_years_eve = email(@feed, 2021, "x", at: Time.utc(2021, 12, 31, 23, 59, 59))
    assert_enqueued_with(job: CompactStorageJob) do
      assert_difference("MediaItem.count", -3) { delete_groups("#{@feed.id}-2021", "#{@spam.feed_id}-2021") }
    end

    assert_select ".flash", text: "Deleted 3 emails"
    assert_empty MediaItem.where(id: [@old, new_years_eve, @spam].map(&:id))
    assert_equal 2, MediaItem.where(id: [@other_year, new_year].map(&:id)).count
    assert_empty LibrariesMediaItem.where(media_item_id: @old.id)
    assert_empty ArticlePage.where(media_item_id: @old.id)
  end

  test "keeps emails that arrived after the page was shown" do
    shown = MediaItem.maximum(:id)
    late = MediaItem.find(MediaItem.insert(
      @old.attributes.merge("id" => shown + 1, "guid" => "late")
    ).first["id"])
    delete_groups("#{@feed.id}-2021", last_id: shown)
    assert_not MediaItem.exists?(@old.id)
    assert MediaItem.exists?(late.id)
  end

  test "never deletes items of other feeds" do
    item = media_items(:youtube_video)
    assert_no_difference("MediaItem.count") { delete_groups("#{item.feed_id}-#{item.created_at.year}") }
  end

  test "refuses anything malformed before deleting" do
    ["2021", "#{@feed.id}-2021 OR 1=1", "#{@feed.id}-20211"].each do |key|
      assert_no_difference("MediaItem.count") { delete_groups("#{@feed.id}-2021", key) }
      assert_select ".flash", text: /Nothing was deleted/
    end
    assert_no_difference("MediaItem.count") { delete_groups("#{@feed.id}-2021", last_id: "x") }
    assert_no_difference("MediaItem.count") { delete_groups }
    assert_select ".flash", text: "Nothing was selected"
  end

  test "shows the storage and compacts it on request" do
    get "/admin/cleanup"
    assert_select "p", text: /not compressed yet/
    assert_enqueued_with(job: CompactStorageJob) { post "/admin/cleanup/compact" }
    assert_redirected_to "/admin/cleanup"
  end

  test "the admin pages of media items work with compressed content" do
    html = "<html><p>old</p></html>"
    @old.update!(description: html)
    get "/admin/media_items"
    assert_response :success
    assert_select "#q_title", 1
    assert_select "#q_description", 0
    get "/admin/media_items/#{@old.id}"
    assert_includes css_select("iframe").first["srcdoc"], html
    get "/admin/media_items/#{@old.id}/edit"
    assert_select "textarea[name='media_item[description]']", text: html
    patch "/admin/media_items/#{@old.id}", params: { media_item: { description: "edited" } }
    assert_equal "edited", @old.reload.description
  end

  test "needs a login" do
    reset!
    host! "admin.#{ENV.fetch('HOSTNAME')}"
    assert_no_difference("MediaItem.count") do
      get "/admin/cleanup"
      assert_redirected_to(/login/)
      post "/admin/cleanup/delete", params: { groups: ["#{@feed.id}-2021"], last_id: MediaItem.maximum(:id) }
      assert_redirected_to(/login/)
    end
  end
end
