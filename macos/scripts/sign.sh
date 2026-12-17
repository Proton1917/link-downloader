#!/bin/bash
set -euo pipefail

app=$1
contents="$app/Contents"
framework="$contents/Frameworks/Sparkle.framework"
sign=(codesign --force --sign "${CODESIGN_IDENTITY:--}")
if [[ -n ${CODESIGN_IDENTITY:-} ]]; then
    sign+=(--timestamp --options runtime)
    for item in "$framework"/Versions/B/XPCServices/*.xpc "$framework/Versions/B/Autoupdate" \
        "$framework/Versions/B/Updater.app" "$framework"; do
        "${sign[@]}" --preserve-metadata=entitlements "$item"
    done
else
    sign+=(--timestamp=none)
fi
for helper in linkctl linkd link-mcp pan-engine; do
    "${sign[@]}" "$contents/MacOS/$helper"
done
video="$contents/Resources/video"
for helper in "$video/bin/ffmpeg" "$video/bin/ffprobe" "$video/python/bin/python3.13"; do
    "${sign[@]}" "$helper"
done
find "$video" -type f \( -name '*.so' -o -name '*.dylib' \) -exec "${sign[@]}" {} +
codesign --verify --strict "$video/bin/deno"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
