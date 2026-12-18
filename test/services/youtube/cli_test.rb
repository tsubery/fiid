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

  test "urls without a valid youtube id are rejected before anything runs" do
    spawned = []
    fake_cmd = ->(args, fixture_key:) { spawned << args; ["{}", "", nil] }
    bad_urls = [
      "https://youtu.be/$(touch${IFS}/tmp/x)",
      "https://www.youtube.com/watch?v=abc;id",
      "https://www.youtube.com/watch?v=`id`",
      "https://www.youtube.com/watch?x=1", # no id at all
      "https://vimeo.com/123456",
      "https://example.com/watch?v=abc",
    ]

    with_singleton_method(Youtube::CLI, :cmd, fake_cmd) do
      bad_urls.each do |url|
        error = assert_raises(ArgumentError, url) { Youtube::CLI.get_video_information(url) }
        assert_match(/no valid YouTube video id/, error.message)
        assert_raises(ArgumentError, url) { Youtube::CLI.stream(url) }
      end
    end
    assert_empty spawned
  end

  test "yt-dlp only gets the canonical url rebuilt from the id" do
    seen = nil
    fake_cmd = ->(args, fixture_key:) { seen = args; ['{"id":"x"}', "", nil] }
    url = "https://www.youtube.com/watch?v=Ab_c-12&list=x&t=$(id)"

    with_singleton_method(Youtube::CLI, :cmd, fake_cmd) do
      Youtube::CLI.get_video_information(url)
    end
    assert_equal ["-j", "--", "https://www.youtube.com/watch?v=Ab_c-12"], seen
  end

  test "playlist ids are limited to the same characters" do
    ["PL$(id)", "PL;id", "PL id", "", nil].each do |id|
      assert_raises(ArgumentError, id.inspect) { Youtube::CLI.get_playlist_information(id) }
    end
  end

  def with_env(name, value)
    original = ENV[name]
    ENV[name] = value
    yield
  ensure
    ENV[name] = original
  end

  test "YT_DLP_COMMAND replaces the default command, split into argv" do
    prefix = %(python3 -Werror -Xdev "/opt/yt dlp/yt_dlp/__main__.py" -q --cookies /opt/cookies.txt)
    with_env("YT_DLP_COMMAND", prefix) do
      assert_equal ["python3", "-Werror", "-Xdev", "/opt/yt dlp/yt_dlp/__main__.py", "-q", "--cookies", "/opt/cookies.txt"],
                   Youtube::CLI.command_prefix
    end
    with_env("YT_DLP_COMMAND", nil) do
      assert_equal ["./bin/yt-dlp"], Youtube::CLI.command_prefix
    end
    with_env("YT_DLP_COMMAND", "  ") do
      assert_raises(ArgumentError) { Youtube::CLI.command_prefix }
    end
  end

  test "the YT_DLP_COMMAND prefix comes first and is not run through a shell" do
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "pwned")
      with_env("YT_DLP_COMMAND", "/bin/echo prefix $(touch #{marker})") do
        stdout, _stderr, status = Youtube::CLI.capture_cmd_output(["-j", "--", "https://www.youtube.com/watch?v=abc"])
        assert status.success?
        assert_equal "prefix $(touch #{marker}) -j -- https://www.youtube.com/watch?v=abc\n", stdout
      end
      assert_not File.exist?(marker)
    end
  end

  test "cmd refuses a shell string" do
    assert_raises(ArgumentError) { Youtube::CLI.cmd("-j url", fixture_key: "x") }
  end
end
