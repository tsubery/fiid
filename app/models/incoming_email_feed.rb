class IncomingEmailFeed < Feed
  SPAM_EMAIL = ENV.fetch('SPAM_EMAIL')

  # Returns [feed, address] for the first recipient that has a feed (address
  # is then the feed's own url), or the spam feed and the first recipient
  # when none has. Addresses compare case-insensitively.
  def self.target_for(recipients)
    recipients = Array(recipients).map { |r| r.to_s.downcase }
    feeds_by_address = where("lower(url) IN (?)", recipients).index_by { |f| f.url.downcase }
    address = recipients.find { |r| feeds_by_address.key?(r) }
    if address
      feed = feeds_by_address.fetch(address)
      return [feed, feed.url]
    end

    logger.info("Unknown recipients #{recipients.inspect}, defaulting to spam feed")
    [find_by!(url: SPAM_EMAIL), recipients.first || SPAM_EMAIL]
  end

  def self.target_feed(email)
    target_for([email]).first
  end

  # Emails are pushed through a webhook so no need to poll
  def self.poll?
    false
  end

  def recent_media_items(*)
    []
  end

  def fill_missing_details
    self.title = url
  end

  def email
    url
  end

  def spam?
    email == SPAM_EMAIL
  end

  def associate_previous_media_items
    media_items << MediaItem.where("lower(sent_to) = ?", email.downcase)
    media_items.each do |media_item|
      libraries.each do |library|
        library.add_media_item(media_item)
      end
    end
  end
end
