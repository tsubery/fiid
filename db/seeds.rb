# Creates the records the app needs: the spam inbox feed, the reading list and
# a default podcast. Idempotent, so it can run at any time.
spam_feed = IncomingEmailFeed.find_or_create_by!(url: IncomingEmailFeed::SPAM_EMAIL)
reading_library = ReadingLibrary.first
podcast_library = Library.where(type: "").find_or_create_by!(title: "Default Podcast")

Rails.logger.info("Seeded spam feed ##{spam_feed.id}, reading library ##{reading_library.id}, podcast library ##{podcast_library.id}")
