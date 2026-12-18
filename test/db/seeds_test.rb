require "test_helper"

class SeedsTest < ActiveSupport::TestCase
  def run_seeds
    load Rails.root.join("db/seeds.rb")
  end

  test "seeds create the records the app needs, from an empty database" do
    MediaItem.delete_all
    Feed.delete_all
    Library.delete_all

    run_seeds

    assert IncomingEmailFeed.exists?(url: IncomingEmailFeed::SPAM_EMAIL)
    assert_equal 1, ReadingLibrary.count
    assert Library.where(type: "").exists?(title: "Default Podcast")
  end

  test "seeds are idempotent" do
    run_seeds
    counts = [Feed.count, Library.count]
    run_seeds
    assert_equal counts, [Feed.count, Library.count]
  end
end
