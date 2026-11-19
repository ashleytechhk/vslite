#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release --product VSLite
products=$(swift build -c release --show-bin-path)
app=VSLite.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp "$products/VSLite" "$app/MacOS/"
strip -x "$app/MacOS/VSLite"
for resource in "$products"/*.bundle; do
    [ -d "$resource" ] || continue
    ditto "$resource" "$app/Resources/$(basename "$resource")"
done
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Resources/SwiftTerm-LICENSE"
cp Info.plist "$app/"
codesign --force --sign - VSLite.app
