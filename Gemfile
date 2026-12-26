source "https://rubygems.org"

gem "rails", ">= 8.0.1"

gem "bootsnap", require: false # Reduces boot times through caching; required in config/boot.rb
gem "pg", "~> 1.1"
gem "puma", ">= 5.0"
gem "tzinfo-data", platforms: %i[windows jruby]

# Admin dashboard. ActiveAdmin 3 needs Sprockets and Sass.
gem "activeadmin", "~> 3.2"
gem "sass-rails"
gem "sprockets-rails"

gem "brotli"
gem "feedjira"
gem "graphql-client"
gem "ostruct"
gem "rollbar"
gem "typhoeus"
gem "validate_url"
gem "webauthn"

group :development, :test do
  gem "debug", platforms: %i[mri windows]
end

group :development do
  gem "brakeman", require: false
  gem "web-console"
end

group :test do
  gem "awesome_print"
  gem "capybara", ">= 3.26"
  gem "pry-rescue"
  gem "rerun", require: false
  gem "rubocop", require: false
  gem "rubocop-rails", require: false
  gem "selenium-webdriver", ">= 4.0.0"
  gem "vcr"
  gem "webmock", "~> 3.23"
end
