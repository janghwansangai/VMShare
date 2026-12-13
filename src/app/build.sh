#!/bin/zsh -f
# VMShare 메뉴 막대 앱 만들기 — install.sh가 실행합니다.
#   zsh build.sh <만들 앱 경로(.app)>
# 이 맥에서 직접 컴파일하고 이 맥에서만 쓰는 서명(ad-hoc)을 붙입니다. 네트워크를 쓰지 않습니다.
\builtin emulate -R zsh
\builtin unalias -m '*' 2>/dev/null
\builtin unfunction -m '*' 2>/dev/null
setopt no_aliases
path=(/usr/bin /bin /usr/sbin /sbin); export PATH
umask 022

OUT_APP=${1:?만들 앱 경로를 주세요}
SRC=${0:A:h}/VMShareBar.swift
SWIFTC=${VMSHARE_SWIFTC:-/usr/bin/swiftc}
[[ $OUT_APP == /?*.app ]] || { print -u2 "앱 경로가 올바르지 않습니다: $OUT_APP"; exit 1 }
[[ -r $SRC ]] || { print -u2 "소스가 없습니다: $SRC"; exit 1 }
[[ -x $SWIFTC ]] || { print -u2 "Swift 컴파일러가 없습니다 ($SWIFTC)"; exit 1 }

BUILD=$(mktemp -d -t vmshare-build) || exit 1
trap 'rm -rf -- "$BUILD"' EXIT
APP="$BUILD/VMShare.app"
mkdir -p -- "$APP/Contents/MacOS" "$APP/Contents/Resources" || exit 1

"$SWIFTC" -O -parse-as-library -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "$BUILD/cache" \
  -o "$APP/Contents/MacOS/VMShare" "$SRC" || { print -u2 "컴파일에 실패했습니다"; exit 1 }

cat >| "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>VMShare</string>
  <key>CFBundleDisplayName</key><string>VMShare</string>
  <key>CFBundleIdentifier</key><string>local.vmshare.bar</string>
  <key>CFBundleExecutable</key><string>VMShare</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

if [[ -z ${VMSHARE_TEST:-} ]]; then
  /usr/bin/codesign --force --sign - "$APP" >/dev/null 2>&1 || { print -u2 "서명에 실패했습니다"; exit 1 }
fi

mkdir -p -- "${OUT_APP:h}" || exit 1
rm -rf -- "$OUT_APP"
mv -- "$APP" "$OUT_APP" || exit 1
print -r -- "만듦: $OUT_APP"
