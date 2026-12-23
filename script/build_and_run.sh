#!/usr/bin/env bash
set -euo pipefail

mode="${1:-run}"
case "$mode" in
  run|--build|--verify|--debug|--logs|--telemetry) ;;
  *) printf 'Usage: %s [--build|--verify|--debug|--logs|--telemetry]\n' "$0" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$root"
version=0.13.1
name=方匣
app="$root/dist/$version/$name.app"
executable="$app/Contents/MacOS/FanWorkbench"
plist="$app/Contents/Info.plist"
resources="$app/Contents/Resources"
icon="$root/Resources/Fangxia.icns"
archives="$resources/7zip"

matching_pids() {
  /bin/ps -axo pid=,comm= | /usr/bin/awk -v path="$executable" '{ pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0==path) print pid }'
}

if [[ ! -s "$icon" ]]; then
  printf '缺少应用图标：%s\n' "$icon" >&2
  exit 1
fi

swift build -c release
build="$(swift build -c release --show-bin-path)"

# Rebuilding must not terminate a running control session or launch a second monitor.
if [[ -n "$(matching_pids)" ]]; then
  printf '目标版本的方匣仍在运行。请退出后重试。\n' >&2
  exit 1
fi
if [[ "$mode" != --build ]] && /usr/bin/pgrep -x FanWorkbench >/dev/null; then
  printf '方匣或旧版 Mac 工具箱正在运行，请先确认风扇为系统自动并退出旧版。\n' >&2
  exit 1
fi

mkdir -p "$app/Contents/MacOS" "$archives" "$resources/liquid-glass"
/usr/bin/install -m 644 "$root/ThirdParty/liquid-glass/"{LICENSE.txt,PROVENANCE.md} "$resources/liquid-glass/"
/usr/bin/install -m 644 "$icon" "$resources/Fangxia.icns"
/usr/bin/install -m 644 "$root/Resources/LauncherAurora.jpg" "$resources/LauncherAurora.jpg"
/usr/bin/install -m 644 "$root/Resources/LauncherAuroraLight.jpg" "$resources/LauncherAuroraLight.jpg"
/usr/bin/install -m 755 "$root/ThirdParty/7zip/7zz" "$archives/7zz"
/usr/bin/install -m 644 "$root/ThirdParty/7zip/"{License.txt,PROVENANCE.md,7z2606-src.tar.xz} "$archives/"
/usr/bin/install -m 755 "$build/FanWorkbench" "$executable"
/usr/bin/install -m 755 "$build/FanSession" "$app/Contents/MacOS/FanSession"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>FanWorkbench</string>
  <key>CFBundleIdentifier</key><string>local.fanworkbench.mac</string>
  <key>CFBundleIconFile</key><string>Fangxia.icns</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>35</string>
  <key>NSAppleEventsUsageDescription</key><string>卸载时，请求访达将你确认的应用本体移到废纸篓。</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
/usr/bin/plutil -lint "$plist" >/dev/null
/usr/bin/codesign --force --sign - "$archives/7zz"
/usr/bin/codesign --force --sign - "$app/Contents/MacOS/FanSession"
/usr/bin/codesign --force --sign - "$app"
# Update the bundle timestamp so Finder refreshes a cached app icon after rebuilding.
/usr/bin/touch "$app"
/usr/bin/codesign --verify --deep --strict "$app"

case "$mode" in
  --build) printf '%s\n' "$app" ;;
  run) /usr/bin/open "$app" ;;
  --verify)
    /usr/bin/open "$app"
    for _ in {1..30}; do
      pids="$(matching_pids)"
      if [[ -n "$pids" ]]; then
        printf '方匣正在运行，PID %s\n' "$pids"
        "$app/Contents/MacOS/FanSession" status
        exit 0
      fi
      sleep 0.1
    done
    printf '应用没有启动。\n' >&2
    exit 1 ;;
  --debug) /usr/bin/lldb -- "$executable" ;;
  --logs|--telemetry)
    /usr/bin/open "$app"
    /usr/bin/log stream --info --style compact --predicate 'process == "FanWorkbench" OR process == "FanSession"' ;;
esac
