#!/bin/bash
# Rebuilds what /read needs from npm: the Tailwind stylesheet and the vendored
# libraries, fonts and icons. The results are committed, so deploying needs
# neither Node nor this script.
#
# Run it after using new Tailwind classes in app/views/read or public/read-app,
# or after changing a version in package.json. The scripts in public/read-app
# (outside vendor/) are edited directly and need no build.
set -euxo pipefail
cd "$(dirname "$0")"

npm ci --ignore-scripts --no-audit --no-fund

vendor=../public/read-app/vendor
icons=../app/views/read/icons
mkdir -p "$vendor" "$icons"
cp node_modules/@hotwired/stimulus/dist/stimulus.js "$vendor/"
cp node_modules/dompurify/dist/purify.es.mjs "$vendor/"
cp node_modules/defuddle/dist/index.js "$vendor/defuddle.js"
cp node_modules/@fontsource-variable/source-serif-4/files/source-serif-4-latin-wght-{normal,italic}.woff2 "$vendor/"
# The source maps aren't vendored
sed -i '/^\/\/# sourceMappingURL=/d' "$vendor"/*.js "$vendor"/*.mjs

for icon in archive arrow-left chevron-left chevron-right cloud-off external-link inbox loader-circle plus settings-2 x; do
  cp "node_modules/lucide-static/icons/$icon.svg" "$icons/"
done

npx --no-install @tailwindcss/cli -i read.css -o ../public/read-app/read.css --minify
test -s ../public/read-app/read.css
