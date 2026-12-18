require "test_helper"

class YoutubeCLI < ActiveSupport::TestCase
  test "input sanitization for playlist id" do
    exception = assert_raises(ArgumentError) {
      Youtube::CLI.get_playlist_information("id';echo injected! '")
    }
    assert_equal exception.message, "The id \"id';echo injected! '\" can be dangerous!"
  end

  test "input sanitation for video id" do
    %w[foo'bar foo"bar].each do |bad_id|
      url = "https://example.com/?video=#{bad_id}"
      exception = assert_raises(ArgumentError) {
        Youtube::CLI.get_video_information(url)
      }
      assert_equal exception.message, "The url #{url.inspect} can be dangerous!"
    end
  end

  test "reject urls with apostrophes" do
    %w[foo'bar foo"bar].each do |bad_id|
      url = "https://example.com/?video=#{bad_id}"

      exception = assert_raises(ArgumentError) {
        Youtube::CLI.stream(url, audio: true)
      }
      assert_equal exception.message, "The url #{url.inspect} can be dangerous!"

      exception = assert_raises(ArgumentError) {
        Youtube::CLI.stream(url)
      }
      assert_equal exception.message, "The url #{url.inspect} can be dangerous!"
    end
  end

  INJECTION_URLS = [
    "https://youtu.be/$(touch${IFS}%{marker})",
    "https://www.youtube.com/watch?v=`touch${IFS}%{marker}`",
    "https://www.youtube.com/watch?v=x;touch${IFS}%{marker}",
  ].freeze

  # Replaces a singleton method for the duration of the block.
  def with_singleton_method(object, name, replacement)
    original = object.method(name)
    object.define_singleton_method(name, &replacement)
    yield
  ensure
    object.define_singleton_method(name, original)
  end

  test "video urls are passed as one argv element and never reach a shell" do
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "pwned")
      spawned = []
      real_capture3 = Open3.method(:capture3)
      # The real spawn path, with /bin/echo standing in for yt-dlp. Through a
      # shell, each URL below would create the marker file.
      fake = ->(*argv) { spawned << argv; real_capture3.call("/bin/echo", *argv.drop(1)) }

      with_singleton_method(Open3, :capture3, fake) do
        INJECTION_URLS.each do |template|
          url = format(template, marker: marker)
          stdout, _stderr, status = Youtube::CLI.capture_cmd_output(["-j", "--", url])
          assert status.success?
          assert_equal "-j -- #{url}\n", stdout, "echo should print the URL literally"
          assert_equal ["./bin/yt-dlp", "-j", "--", url], spawned.last
        end
      end
      assert_not File.exist?(marker), "a URL was executed by a shell"
    end
  end

  test "get_video_information spawns argv and keeps the old fixture key" do
    url = "https://www.youtube.com/watch?v=test-fixture-key"
    seen = nil
    fake = ->(args, fixture_key:) { seen = [args, fixture_key]; ['{"id":"x"}', "", nil] }

    with_singleton_method(Youtube::CLI, :cmd, fake) do
      assert_equal({ "id" => "x" }, Youtube::CLI.get_video_information(url))
    end
    assert_equal [["-j", "--", url], %(-j "#{url}")], seen
  end

  test "get_playlist_information spawns argv and keeps the old fixture key" do
    seen = nil
    fake = ->(args, fixture_key:) { seen = [args, fixture_key]; ["line\n", "", OpenStruct.new(exitstatus: 0)] }

    with_singleton_method(Youtube::CLI, :cmd, fake) do
      assert_equal "line\n", Youtube::CLI.get_playlist_information("PLabc", length: 7)
    end
    assert_equal [["-j", "-I1:7", "--flat-playlist", "--", "PLabc"], %(-j -I1:7 --flat-playlist "PLabc")], seen
  end

  test "cmd refuses a shell string" do
    assert_raises(ArgumentError) { Youtube::CLI.cmd("-j url", fixture_key: "x") }
  end
end
