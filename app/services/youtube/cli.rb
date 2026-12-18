require 'ostruct'

module Youtube
  class CLI
    class << self
      DL_BINARY = "./bin/yt-dlp".freeze
      PLAYLIST_LENGTH=100

      def sanitize_id!(id)
        unless id =~ /\A[a-z0-9\-_]+\z/i
          raise(ArgumentError, "The id #{id.inspect} can be dangerous!")
        end
      end

      # Commands are spawned without a shell (argv arrays), so this check is
      # defence in depth rather than what keeps a URL from being executed.
      def sanitize_url!(url)
        if url =~ /['"]/
          raise(ArgumentError, "The url #{url.inspect} can be dangerous!")
        end
      end

      def get_video_information(url)
        sanitize_url!(url)
        # "--" ends option parsing, so a URL can never be read as a yt-dlp flag.
        stdout, stderr = cmd(["-j", "--", url], fixture_key: "-j \"#{url}\"")
        if stderr.present?
          Rails.logger.error(stderr)
        end
        errors = stderr.lines.grep(/ERROR/)
        if errors.empty? && stdout.present?
          JSON.parse(stdout)
        else
          {
            "title" => errors.first,
            "uploader" => "unknown",
            "upload_date" => "1970-01-01",
            "duration" => 0,
            "description" => stderr
          }
        end
      end

      def get_playlist_information(id, length: PLAYLIST_LENGTH)
        sanitize_id!(id)
        raise ArgumentError, "length must be a positive Integer, got #{length.inspect}" unless length.is_a?(Integer) && length.positive?

        stdout, stderr, status = cmd(
          ["-j", "-I1:#{length}", "--flat-playlist", "--", id],
          fixture_key: "-j -I1:#{length} --flat-playlist \"#{id}\""
        )
        if status.exitstatus.zero?
          stdout
        else
          raise stderr
        end
      end

      def stream(url, audio: false, &block)
        sanitize_url!(url)
        argv = [DL_BINARY, "-r", "50M", "-q", "--no-call-home"]
        argv += ["--format", "bestaudio", "--extract-audio"] if audio
        argv += ["-o", "-", "--", url]
        Rails.logger.info("Streaming #{argv.inspect}")
        Open3.popen3(*argv, &block)
      end

      # args: argv for yt-dlp, never joined into a shell string.
      # fixture_key: the string test fixtures are named by. It is the command
      # line as it was written before commands were spawned without a shell,
      # so recorded fixtures keep matching.
      def cmd(args, fixture_key:)
        raise ArgumentError, "args must be an Array of Strings, got #{args.inspect}" unless args.is_a?(Array) && args.all?(String)

        if Rails.env.test?
          args_hash = Digest::MD5.hexdigest(fixture_key)
          caller_method = caller.first.split(".").last.gsub(/[^a-z_]/, '')
          fixture_file = "test/fixtures/youtube_cli/#{caller_method}-#{args_hash}.json"
          if File.exist?(fixture_file)
            stdout, stderr, status_attrs = JSON.parse(File.read(fixture_file))
            status = OpenStruct.new(status_attrs)
          end
        end

        unless stdout && stderr && status
          stdout, stderr, status = capture_cmd_output(args)
          fixture_file && File.write(fixture_file, [stdout, stderr, status].to_json)
        end

        [stdout, stderr, status]
      end

      def capture_cmd_output(args)
        argv = [DL_BINARY, *args]
        Rails.logger.info("Executing #{argv.inspect}")
        Open3.capture3(*argv)
      end
    end
  end
end
