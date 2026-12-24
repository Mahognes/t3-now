#!/bin/zsh
# Usage: ./build.sh [install|zip|test]
#   (nothing)  build "build/T3 Now.app" for Apple silicon and Intel
#   install    build, copy to ~/Applications and start it
#   zip        build and pack build/T3-Now.zip
#   test       run the tests
set -e
cd "${0:A:h}"
NAME=${NAME:-T3 Now}; EXEC=${EXEC:-T3Now}; ID=${ID:-io.github.mahognes.t3now}; VERSION=${VERSION:-1.2.0}
OUT=build; APP="$OUT/$NAME.app"
mkdir -p $OUT

if [[ $1 == test ]]; then
  swiftc -swift-version 5 Sources/Store.swift Sources/Wake.swift Tests/main.swift -lsqlite3 -o $OUT/tests
  exec $OUT/tests
fi

pids=()
for arch in arm64 x86_64; do
  swiftc -O -wmo -swift-version 5 -target $arch-apple-macos14.0 Sources/*.swift -lsqlite3 -o "$OUT/$EXEC-$arch" & pids+=$!
done
for p in $pids; do wait $p; done

rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
lipo -create "$OUT/$EXEC-arm64" "$OUT/$EXEC-x86_64" -output "$APP/Contents/MacOS/$EXEC"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleExecutable</key><string>$EXEC</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force -s - "$APP" 2>/dev/null
echo "Built $APP"

case $1 in
  install)
    pkill -x "$EXEC" || true
    mkdir -p ~/Applications; rm -rf ~/Applications/"$NAME.app"; cp -R "$APP" ~/Applications/
    sleep 0.5; open ~/Applications/"$NAME.app"
    echo "Installed ~/Applications/$NAME.app" ;;
  zip)
    ditto -c -k --norsrc --noextattr --keepParent "$APP" $OUT/T3-Now.zip
    echo "Packed $OUT/T3-Now.zip" ;;
esac
