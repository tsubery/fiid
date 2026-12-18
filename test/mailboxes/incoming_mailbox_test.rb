require "test_helper"

class IncomingMailboxTest < ActionMailbox::TestCase
  test "receive mail to unmonitored inbox" do
    assert 0, feeds(:spam).media_items.count
    receive_inbound_email_from_mail \
      to: '"someone" <someone@example.com>',
      from: '"Spammer" <else@example.com>',
      subject: "Hello world!",
      body: "Hello?"
    assert 1, feeds(:spam).media_items.count
    media_item = feeds(:spam).media_items.first
    assert_equal "Spammer - Hello world!", media_item.title
    assert_in_delta media_item.published_at, Time.zone.now, 3
    assert_equal "http://admin.#{ENV.fetch('HOSTNAME')}/admin/media_items/#{media_item.id}", media_item.url
    assert_equal "text/html", media_item.mime_type
    assert_equal "else@example.com", media_item.author
    assert_equal "someone@example.com", media_item.sent_to
  end

  test "receive mail to a monitored inbox" do
    assert 0, feeds(:newsletter).media_items.count
    library = feeds(:newsletter).libraries.create(title: 'email test')
    receive_inbound_email_from_mail \
      to: '"someone" <newsletter@example.com>',
      from: '"Newsletter Author" <else@example.com>',
      subject: "Hello world!",
      body: "Hello?"
    assert 1, feeds(:newsletter).media_items.count
    media_item = feeds(:newsletter).media_items.first
    assert_equal "Newsletter Author - Hello world!", media_item.title
    assert_in_delta media_item.published_at, Time.zone.now, 3
    assert_equal "http://admin.#{ENV.fetch('HOSTNAME')}/admin/media_items/#{media_item.id}", media_item.url
    assert_equal "text/html", media_item.mime_type
    assert_equal "else@example.com", media_item.author
    assert_equal [media_item], library.media_items.to_a
    assert_equal "newsletter@example.com", media_item.sent_to
  end

  test "mail without a From header is stored instead of failing" do
    inbound_email = receive_inbound_email_from_mail(to: "newsletter@example.com", subject: "No sender", body: "Hi")
    assert inbound_email.delivered?, "status: #{inbound_email.status}"

    media_item = feeds(:newsletter).media_items.sole
    assert_equal "No sender", media_item.title
    assert_equal "", media_item.author
  end

  test "mail without From or Subject gets a placeholder title" do
    receive_inbound_email_from_mail(to: "newsletter@example.com", body: "Hi")
    assert_equal IncomingMailbox::NO_SUBJECT, feeds(:newsletter).media_items.sole.title
  end

  test "a feed address in Cc is found even when To is someone else" do
    receive_inbound_email_from_mail(
      to: "someone@example.com", cc: '"List" <Newsletter@Example.com>',
      from: "else@example.com", subject: "cc'd", body: "Hi"
    )
    assert_equal 0, feeds(:spam).media_items.count
    media_item = feeds(:newsletter).media_items.sole
    assert_equal "newsletter@example.com", media_item.sent_to
  end

  test "a feed address in Bcc or X-Original-To is found" do
    receive_inbound_email_from_mail(to: "someone@example.com", bcc: "newsletter@example.com", from: "a@example.com", subject: "bcc", body: "Hi")
    receive_inbound_email_from_mail(to: "someone@example.com", from: "a@example.com", subject: "envelope", body: "Hi") do |mail|
      mail["X-Original-To"] = "newsletter@example.com"
    end
    assert_equal %w[bcc envelope], feeds(:newsletter).media_items.order(:id).map { |m| m.title.split(" - ").last }
    assert_equal 0, feeds(:spam).media_items.count
  end

  test "processing the same email twice stores it once" do
    inbound_email = create_inbound_email_from_mail(to: "newsletter@example.com", from: "a@example.com", subject: "Twice", body: "Hi")
    2.times { IncomingMailbox.receive(inbound_email) }

    assert_equal 1, feeds(:newsletter).media_items.count
    assert_equal "email:#{inbound_email.message_id}:#{inbound_email.message_checksum}", feeds(:newsletter).media_items.sole.guid
  end
end
