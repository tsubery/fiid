# Fiid [![CI](https://github.com/tsubery/fiid/actions/workflows/ci.yml/badge.svg)](https://github.com/tsubery/fiid/actions/workflows/ci.yml)

This app purpose is to manage personal media libraries of videos, audio & articles. It basically organizes all the feeds i like to listen/watch into a personal podcast feed and includes a built-in reading app for articles. Most notable features are:
* Built-in reading list
  *  Syncronize multiple rss feeds into a reading list
  *  Accept emails, render them as web pages and serve them as articles, similar functionality to [kill-the-newsletter](https://github.com/leafac/kill-the-newsletter)
  *  Add a particular webpage whenever content changes as a workaround for sites that lack rss
* Organize videos/podcasts into a personal podcast
  * Synchronize multiple youtube channels & playlists and present their audio or video content as podcast episodes

## Main concepts
1. *Media Item* - Can represent a webpage, received email or a youtube video.
2. *Feed* - A source for media items. Can represent an RSS feed, YouTube playlist, Youtube Channel or an Email Inbox.
3. *Library* - A destination for media items. A Library can represent a personal podcast that is compatible with PocketCasts or a reading list. It should be compatible with other podcast apps but I haven't tested it.

## Deployment
Pretty standard Ruby on Rails app. Should be straightforward to run it on Heroku or and platform with minor tweaks. The following environment variables are used.
* `PGUSER` - Postgres Database user name
* `PGPASSWORD` - Postgres Database password
* `PGHOST` - Postgres Database Hostname
* `PGPORT` - Posgtres Database Port (defaults to 5432 if missing)
* `SECRET_KEY` - That's a simple token that is used to authenticate a session by admin dashboard. The app is intended to be personal so there's no need for a management system for multiple users.
* `RAILS_INBOUND_EMAIL_PASSWORD` - A password that is used by email gateway (Tested with SendGrid).
* `SPAM_EMAIL` - A default email inbox when target mailbox is not found. In case it's not assing to any library emails would be stored but only be visible on admin dashboard. Works great as a replacement for temporary emails services but avoids blacklisted domains.
* `HOSTNAME` - Domain name to be used in link generation

Running `rails db:seed` creates the reading list, a default podcast library and the spam inbox feed. It is idempotent.

Video downloads need [yt-dlp](https://github.com/yt-dlp/yt-dlp/) and `ffprobe` on the `PATH`. yt-dlp runs as `./bin/yt-dlp` unless `YT_DLP_COMMAND` sets another invocation (e.g. `python3 /path/to/yt_dlp/__main__.py --cookies /path/to/cookies.txt`). It is used both for metadata (the app adds `-j`) and for downloads (the app adds `-o <path>`), so leave `-j` out of it. It is split into words like a shell would, but never run through one. Only YouTube URLs with a plain video id (`[A-Za-z0-9_-]`) are passed to yt-dlp.

## Usage
### Admin endpoints
Accessing `/admin` on the deployed domain redirects to `/login`. Using the `SECRET_KEY` as a password should authenticate the session forever. When authenticated admin presents a dashboard with recent media items and top links to activeadmin database managements. Navigating to `/admin/feeds/new` shows a form where a url for a rss feed, youtube channel or youtube playlist can be added. The association with libraries controls where media items would be routed. For YouTube channels the app expects rss url with the structure `https://www.youtube.com/feeds/videos.xml?channel_id=XXXXX` that can be found by viewing the html source of channels. If url is not recognized as Youtube Playlist/Channel it is defaults to treating it as RSS feed.

The `Cleanup` tab shows how much space emails take by feed and year, and deletes the selected ones. Deleting also starts `CompactStorageJob`, which gives the freed space back to the disk little by little, without blocking the table. To trace it, filter the log on `[EmailCleanup]` and `[CompactStorage]`.

The content of media items and the pages of articles are stored compressed with Brotli. After upgrading from a version that didn't, compress what is there with "Compress and shrink" on the same tab, or `bin/rails runner CompactStorageJob.perform_now`. The latter is better for a large database, as the web server may stop its process, and the job with it, when nobody uses the app. It can be interrupted and started again. SQL can't search the content: use `MediaItem#description` and `ArticlePage#html`.

### Public endpoints
Videos are accessible using `/media_items/:media_item_id/video`.
Podcasts are accessible using `/podcasts/:library_id`. This link should be added to a podcast app.

### Reading app
`/read` on the admin subdomain is a reading app for the same reading list as `/admin/reading_list`; both can be used side by side. It shows articles without the clutter of the original page, works on phones, downloads the listed articles ahead of time, and keeps them for reading offline (offline needs https). Articles of the same feed that follow each other are grouped, emails by sender.

* Original pages are downloaded by `FetchArticlePagesJob` into `article_pages` and kept for good, also after archiving. The browser extracts the article from them.
* The scripts are in `public/read-app` and need no build step.
* The stylesheet and the libraries in `public/read-app/vendor` are committed, so deploying needs no Node. Run `read-app/build.sh` after using new Tailwind classes or changing a library's version.
* To trace what it does, filter the browser console on `[read:` and the Rails log on `[Read]`, `[ArticlePage]` and `[FetchArticlePagesJob]`.

#### Missing features
Right now feeds are refreshed after incoming requests (an `after_action` in `ApplicationController`), typically the podcast app polling its feed. In order to use the app without podcast feature, a different scheduling mechanism should be implemented. As a workaround, using load balancer healthcheck could be used to trigger the app to refresh content.

## Important Disclaimer
This app is provided as is under the terms of [MIT License](LICENSE).
Please check the terms of service of any 3rd party including Youtube before using this app with their services.
