class IncomingMailbox < ApplicationMailbox
  NO_SUBJECT = "(no subject)".freeze

  def process
    recipients = recipient_addresses
    feed, dest = IncomingEmailFeed.target_for(recipients)

    # Stable per message, so processing the same email again is a no-op
    # instead of a duplicate item.
    guid = "email:#{inbound_email.message_id}:#{inbound_email.message_checksum}"
    if (existing = feed.media_items.find_by(guid: guid))
      logger.info("IncomingMailbox: #{guid} already stored as media item ##{existing.id}, skipping")
      return
    end

    title = [sender_display_name, mail.subject].map(&:presence).compact.join(" - ").presence || NO_SUBJECT
    logger.info("IncomingMailbox: #{guid} for #{dest.inspect} -> feed ##{feed.id} (recipients #{recipients.inspect}), title #{title.inspect}")

    new_media_item = feed.media_items.create!(
      author: Array(mail.from).join(","),
      title: title,
      published_at: mail.date || Time.current,
      description: mail.html_part&.decoded || mail.body.to_s,
      url: MediaItem.temporary_url,
      guid: guid,
      mime_type: "text/html",
      sent_to: dest
    )
    feed.touch(:last_sync)
    feed.libraries.each { |l| l.add_media_item(new_media_item) }
    logger.info("IncomingMailbox: stored media item ##{new_media_item.id} in #{feed.libraries.size} library(ies)")
  end

  private

  # To, Cc, Bcc, X-Original-To and X-Forwarded-To, in that order, as bare
  # lowercase addresses. Mail sent to a list, or with our address in Bcc,
  # still reaches the right feed.
  def recipient_addresses
    mail.recipients.filter_map do |recipient|
      address = begin
        Mail::Address.new(recipient.to_s).address
      rescue Mail::Field::ParseError
        recipient.to_s
      end
      address&.strip&.downcase.presence
    end.uniq
  end

  # Malformed From headers parse as fields with errors; their raw text is the
  # best name there is. A missing From header gives no name at all.
  def sender_display_name
    from = mail[:from]
    return nil if from.nil?
    return from.to_s if from.errors.any?

    from.display_names.first
  end
end
