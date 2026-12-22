require "test_helper"

# MediaItem#cache_video with a fake yt-dlp set through YT_DLP_COMMAND. The
# fake is a Ruby one-liner that receives the same argv the real command gets.
class MediaItemDownloadTest < ActiveSupport::TestCase
  RUBY = Shellwords.escape(RbConfig.ruby)

  def fake_yt_dlp(script)
    # "--" stops ruby from reading the yt-dlp flags (-o) as its own
    "#{RUBY} -e #{Shellwords.escape(script)} --"
  end

  # Writes the URL it was given into the -o path, like a successful download.
  WRITES_OUTPUT = 'i = ARGV.index("-o"); File.write(ARGV[i + 1], "video of #{ARGV.last}")'

  def with_env(name, value)
    original = ENV[name]
    ENV[name] = value
    yield
  ensure
    ENV[name] = original
  end

  def with_constant(name, value)
    original = MediaItem.const_get(name)
    MediaItem.send(:remove_const, name)
    MediaItem.const_set(name, value)
    yield
  ensure
    MediaItem.send(:remove_const, name)
    MediaItem.const_set(name, original)
  end

  setup do
    @video = media_items(:youtube_video)
    @video.update_columns(mime_type: MediaItem::VIDEO_MIME_TYPE, reachable: true, duration_seconds: 300)
    @video.define_singleton_method(:probe_cached_duration) { 300.0 }
    # Every test uses the same fixture id, so the real path under public/ would
    # be shared by the parallel test workers.
    @cache_dir = cache_dir = Dir.mktmpdir("media_item_download")
    @video.define_singleton_method(:video_cache_file_path) { File.join(cache_dir, "video") }
  end

  teardown do
    FileUtils.rm_rf(@cache_dir)
  end

  test "a successful download is moved into the cache" do
    with_env("YT_DLP_COMMAND", fake_yt_dlp(WRITES_OUTPUT)) { @video.cache_video }

    assert @video.video_cached?
    assert_equal "video of https://www.youtube.com/watch?v=2gqjFoVkHbo", File.read(@video.video_cache_file_path)
    assert_not File.exist?(File.join(@cache_dir, "partial")), "staging dir left behind"
  end

  test "download argv is the command prefix, output path and canonical url" do
    with_env("YT_DLP_COMMAND", "yt-dlp-wrapper --cookies /tmp/c.txt") do
      assert_equal ["yt-dlp-wrapper", "--cookies", "/tmp/c.txt", "-o", "out/video", "--", "https://www.youtube.com/watch?v=2gqjFoVkHbo"],
                   Youtube::CLI.download_argv("https://youtu.be/2gqjFoVkHbo", "out/video")
    end
  end

  test "a failed download leaves no cache file" do
    with_env("YT_DLP_COMMAND", fake_yt_dlp(WRITES_OUTPUT + "; exit 1")) { @video.cache_video }

    assert_not @video.video_cached?
    assert_not File.exist?(File.join(@cache_dir, "partial"))
  end

  test "a hung download is killed after the timeout" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    with_constant(:DOWNLOAD_TIMEOUT, 1.second) do
      with_constant(:DOWNLOAD_KILL_GRACE, 1.second) do
        with_env("YT_DLP_COMMAND", fake_yt_dlp("sleep 60")) { @video.cache_video }
      end
    end

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
    assert_not @video.video_cached?
  end

  test "a url without a valid youtube id is never downloaded" do
    @video.update_columns(url: "https://www.youtube.com/watch?v=x;id")
    with_env("YT_DLP_COMMAND", fake_yt_dlp(WRITES_OUTPUT)) do
      assert_raises(ArgumentError) { @video.cache_video }
    end
    assert_not @video.video_cached?
  end
end
