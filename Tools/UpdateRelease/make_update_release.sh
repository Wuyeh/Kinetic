#!/bin/zsh
# Module 54：把一份已签名的 Kinetic.app 打成 Sparkle 更新包，并生成只含这一个版本的 appcast.xml。
#
# 用法：Tools/UpdateRelease/make_update_release.sh [选项] <Kinetic.app> <输出目录> <下载地址前缀> [私钥文件]
#   下载地址前缀：这个版本更新包对外的目录地址，appcast 里的 enclosure 用它拼出下载地址。
#                 GitHub Releases 用每个版本自己的目录，例如 https://github.com/Wuyeh/Kinetic/releases/download/v1.2.0/。
#   私钥文件：默认 ~/Library/Application Support/Kinetic Release/update_ed25519.key（generate_update_key.swift 生成）。
# 选项：
#   --archive <zip>                 用已经打好的 Kinetic-<版本>-<构建号>.zip（发行包里那一份），签名对应的就是上传的那个文件。
#   --release-notes <文件>          .md / .html / .txt，嵌进 appcast，更新窗口里显示。
#   --full-release-notes-url <URL>  更新窗口里「版本历史」打开的页面。
#   --link <URL>                    App 里下载失败时让用户去的页面。
#   --sparkle-bin <目录>            Sparkle 的 bin 目录（generate_appcast、sign_update）；默认在项目 .build 下找。
# 每次都在一个空的临时目录里生成，所以 appcast 只有这一个版本：旧版本从 GitHub 的 latest 地址读到的永远是最新一版。
# 输出目录里写 appcast.xml 和更新包；把 appcast.xml 和更新包上传到下载地址前缀指向的位置即可。
set -euo pipefail

usage="用法：$0 [--archive zip] [--release-notes 文件] [--full-release-notes-url URL] [--link URL] [--sparkle-bin 目录] <Kinetic.app> <输出目录> <下载地址前缀> [私钥文件]"
archive_in=""; notes=""; full_notes_url=""; link=""; sparkle_bin=""
while (( $# )) && [[ "$1" == --* ]]; do
    (( $# >= 2 )) && [[ -n "$2" && "$2" != --* ]] || { print -u2 -- "$1 缺少参数"; exit 64; }
    case "$1" in
        --archive) archive_in="${2:A}" ;;
        --release-notes) notes="${2:A}" ;;
        --full-release-notes-url) full_notes_url="$2" ;;
        --link) link="$2" ;;
        --sparkle-bin) sparkle_bin="${2:A}" ;;
        *) print -u2 "未知参数：$1"; print -u2 "$usage"; exit 64 ;;
    esac
    shift 2
done
(( $# >= 3 )) || { print -u2 "$usage"; exit 64; }
app="${1:A}"
out="${2:A}"
prefix="$3"
key="${4:-$HOME/Library/Application Support/Kinetic Release/update_ed25519.key}"
root="${0:A:h:h:h}"

[[ "$prefix" == */ ]] || prefix="$prefix/"
[[ "$prefix" == https://* || "$prefix" == http://127.0.0.1* || "$prefix" == http://localhost* || "$prefix" == file://* ]] \
    || { print -u2 "下载地址前缀必须是 https（本机验收可用 http://127.0.0.1 或 file://）：$prefix"; exit 64; }
[[ -d "$app" && -f "$app/Contents/Info.plist" ]] || { print -u2 "不是 App：$app"; exit 66; }
[[ -f "$key" ]] || { print -u2 "找不到私钥：$key"; exit 66; }
[[ -z "$archive_in" || -f "$archive_in" ]] || { print -u2 "找不到更新包：$archive_in"; exit 66; }
[[ -z "$notes" || ( -f "$notes" && "${notes:e}" == (md|html|txt) ) ]] || { print -u2 "更新说明必须是存在的 .md / .html / .txt：$notes"; exit 66; }
codesign --verify --deep --strict "$app" || { print -u2 "App 签名校验失败：$app"; exit 65; }

if [[ -z "$sparkle_bin" ]]; then
    tool=$(find "$root/.build" -path "*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast" -type f 2>/dev/null | head -1 || true)
    sparkle_bin="${tool:h}"
fi
[[ -x "$sparkle_bin/generate_appcast" && -x "$sparkle_bin/sign_update" ]] \
    || { print -u2 "找不到 Sparkle 的 generate_appcast / sign_update：先构建一次 Kinetic（解析 Sparkle 包），或用 --sparkle-bin 指定"; exit 69; }

short=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$app/Contents/Info.plist")
name="Kinetic-$short-$build"

staging=$(mktemp -d "${TMPDIR:-/tmp}/kinetic-appcast.XXXXXX")
trap 'rm -rf "$staging"' EXIT
if [[ -n "$archive_in" ]]; then
    # 给的更新包必须就是这一份 App：版本号、构建号一致。
    packed=$(unzip -p "$archive_in" "Kinetic.app/Contents/Info.plist" 2>/dev/null > "$staging/Info.plist" \
        && /usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$staging/Info.plist" 2>/dev/null || true)
    rm -f "$staging/Info.plist"
    [[ "$packed" == "$build" ]] || { print -u2 "更新包里的构建号「$packed」与 App 的 $build 不一致：$archive_in"; exit 65; }
    cp "$archive_in" "$staging/$name.zip"
else
    ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/$name.zip"
fi
[[ -z "$notes" ]] || cp "$notes" "$staging/$name.${notes:e}"

appcast_options=(--ed-key-file "$key" --download-url-prefix "$prefix" --maximum-versions 1 --maximum-deltas 0)
[[ -z "$notes" ]] || appcast_options+=(--embed-release-notes)
[[ -z "$full_notes_url" ]] || appcast_options+=(--full-release-notes-url "$full_notes_url")
[[ -z "$link" ]] || appcast_options+=(--link "$link")
"$sparkle_bin/generate_appcast" "${appcast_options[@]}" "$staging" > "$staging.log" 2>&1 \
    || { cat "$staging.log" >&2; rm -f "$staging.log"; print -u2 "generate_appcast 失败"; exit 1; }
rm -f "$staging.log"

# 检查生成结果：正好一个版本，下载地址是前缀 + 包名，长度与签名对得上这个包。
python3 -I - "$staging/appcast.xml" "$prefix$name.zip" "$build" "$short" "$staging/$name.zip" <<'PY' > "$staging/signature" || { print -u2 "appcast 检查失败"; exit 1; }
import os, sys, xml.etree.ElementTree as ET
sys.excepthook = lambda kind, error, trace: print(error, file=sys.stderr)
path, url, build, short, archive = sys.argv[1:]
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
items = ET.parse(path).getroot().findall("./channel/item")
assert len(items) == 1, f"appcast 有 {len(items)} 个版本"
item = items[0]
enclosure = item.find("enclosure")
assert enclosure is not None, "没有 enclosure"
s = "{" + ns["sparkle"] + "}"
assert enclosure.get("url") == url, f"下载地址是 {enclosure.get('url')}，期望 {url}"
assert item.findtext("sparkle:version", namespaces=ns) == build, "sparkle:version 不是构建号"
assert item.findtext("sparkle:shortVersionString", namespaces=ns) == short, "shortVersionString 不对"
assert int(enclosure.get("length")) == os.path.getsize(archive), "length 与更新包大小不一致"
signature = enclosure.get(s + "edSignature")
assert signature, "没有 EdDSA 签名（私钥与 App 的 SUPublicEDKey 不配对，或 App 没有 SUPublicEDKey）"
print(signature)
PY
"$sparkle_bin/sign_update" --verify --ed-key-file "$key" "$staging/$name.zip" "$(< "$staging/signature")" \
    || { print -u2 "更新包签名校验失败"; exit 65; }

mkdir -p "$out"
cp "$staging/appcast.xml" "$out/appcast.xml"
cp "$staging/$name.zip" "$out/$name.zip"
print "更新包：$out/$name.zip"
print "appcast：$out/appcast.xml（1 个版本，下载地址 $prefix$name.zip）"
