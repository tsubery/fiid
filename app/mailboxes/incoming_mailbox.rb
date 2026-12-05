class IncomingMailbox < ApplicationMailbox
  def process
    dest = mail&.to&.first || IncomingEmailFeed::SPAM_EMAIL
    feed = IncomingEmailFeed.target_feed(dest)
    from = mail[:from]
    display_name = from.errors.empty? ? from&.display_names&.first : from.to_s
    new_media_item = feed.media_items.create!(
      author: Array(mail.from).join(","),
      title: [display_name, mail.subject].compact.join(" - "),
      published_at: mail.date,
      description: mail.html_part&.decoded || mail.body.to_s,
      url: MediaItem.temporary_url,
      guid: Digest::MD5.hexdigest(Time.zone.now.to_s + mail.body.to_s),
      mime_type: "text/html",
      sent_to: dest
    )
    feed.touch(:last_sync)
    feed.libraries.each { |l| l.add_media_item(new_media_item) }
  end
end
