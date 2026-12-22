#!/bin/bash
# Cài CutX: biên dịch và ký ngay trên máy này, rồi cài vào Applications.
# Chạy:  bash ~/Downloads/install-cutx.sh
set -euo pipefail

ID="net.dncloud.cutx"
say()  { printf '\n==> %s\n' "$1"; }
fail() { printf '\nLỖI: %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "Script này chỉ chạy trên macOS."
[ "$(id -u)" -ne 0 ] || fail "Đừng chạy bằng sudo."
OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$OS_MAJOR" -ge 13 ] || fail "Cần macOS 13 trở lên."

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --sdk macosx --find clang >/dev/null 2>&1; then
    xcode-select --install 2>/dev/null || true
    fail "Máy chưa có Command Line Tools. Bấm Install ở cửa sổ vừa hiện, đợi xong rồi chạy lại lệnh này."
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/cutx.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/CutX.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/CutX.iconset"

cat > "$WORK/CutX.m" <<'CUTX_SOURCE_END'
@@SOURCE@@
CUTX_SOURCE_END

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleName</key><string>CutX</string>
    <key>CFBundleExecutable</key><string>CutX</string>
    <key>CFBundleIconFile</key><string>CutX</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

say "Biên dịch"
xcrun --sdk macosx clang -fobjc-arc -O2 -mmacosx-version-min=13.0 \
    -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
    "$WORK/CutX.m" -o "$APP/Contents/MacOS/CutX" || fail "Biên dịch không được. Chụp phần lỗi ở trên gửi lại cho Claude."

if "$APP/Contents/MacOS/CutX" --iconset "$WORK/CutX.iconset" 2>/dev/null; then
    iconutil -c icns "$WORK/CutX.iconset" -o "$APP/Contents/Resources/CutX.icns" || true
fi

say "Ký trên máy này"
codesign --force --sign - --identifier "$ID" "$APP"
codesign --verify --strict "$APP" || fail "Chữ ký không hợp lệ."

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
TARGET="$DEST/CutX.app"
if [ -e "$TARGET" ]; then
    OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
    [ "$OLD_ID" = "$ID" ] || fail "$TARGET là một app khác, mình không ghi đè."
fi

say "Cài vào $TARGET"
pkill -x CutX 2>/dev/null || true
sleep 1
rm -rf "$TARGET"
ditto "$APP" "$TARGET"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" || true

# Mỗi lần build có chữ ký mới, nên xoá quyền cũ của riêng CutX để không bị kẹt "đã bật mà vẫn thiếu".
tccutil reset Accessibility "$ID" >/dev/null 2>&1 || true

if pgrep -x cmdX >/dev/null 2>&1; then
    printf '\nLưu ý: app cmdX cũ vẫn đang chạy. Nên thoát nó và xoá khỏi Applications.\n'
fi

open "$TARGET"
cat <<'DONE'

Xong. Còn một bước:
  1. Ở hộp thoại vừa hiện, bấm "Open System Settings" (Mở Cài đặt hệ thống).
  2. Bật công tắc CutX trong mục Accessibility (Trợ năng).
Biểu tượng tam giác trên thanh menu đổi thành cái kéo là dùng được.
DONE
