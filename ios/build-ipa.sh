#!/bin/bash
# 打包真机 IPA → 放到共享文件夹的「包」目录
#
# 用法：  ./build-ipa.sh
# 产物：  <共享文件夹>/包/ResumeAI.ipa
#
# 行为：
#   · 产物固定落在共享文件夹的「包」目录，文件名固定 ResumeAI.ipa，每次**覆盖**同名文件
#   · 刻意**不清理**该目录下其他 .ipa —— 「包」里还放着别的项目的包，全删会误伤
#   · 不生成安装说明
#
# 这是一个「未签名」包：iLoader / Sideloadly / AltStore 会用自己的 Apple ID 重新签名后安装。

set -euo pipefail

PROJ_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(cd "$PROJ_DIR/../../.." && pwd)/包"
IPA_NAME="ResumeAI.ipa"

cd "$PROJ_DIR"
if command -v xcodegen >/dev/null; then
  echo "▶︎ 重新生成 Xcode 工程"
  xcodegen generate >/dev/null
else
  [ -f ResumeAI.xcodeproj/project.pbxproj ] || {
    echo "❌ 缺少 xcodegen，且已有 Xcode 工程也不存在"
    exit 1
  }
  echo "▶︎ 未安装 xcodegen，使用已有 Xcode 工程"
fi

# ── 受限执行环境的兜底 ──
# Swift 编译时会用 sandbox-exec 把宏插件关起来跑。如果本进程已经处在沙箱里，
# 嵌套沙箱会失败（sandbox_apply: Operation not permitted），
# 于是 @Model / @Query 等宏全部报 "malformed response" 而无法展开。
# 先探测一次：不行才关掉这层插件沙箱（只影响 Apple 自家宏，本地自建包无实际风险）。
EXTRA_FLAGS=""
if ! sandbox-exec -p '(version 1)(allow default)' true 2>/dev/null; then
  echo "▶︎ 检测到受限执行环境（无法嵌套沙箱）"
  echo "   关闭 Swift 宏插件沙箱，否则宏无法展开"
  EXTRA_FLAGS="OTHER_SWIFT_FLAGS=-disable-sandbox"
fi

echo "▶︎ 编译真机 release（不签名）"
# 注意：$EXTRA_FLAGS 故意不加引号（值里没有空格）。
# macOS 自带的 /bin/bash 是 3.2，`set -u` 下空数组用 "${arr[@]}" 会报未绑定变量，
# 所以这里用普通字符串而不是数组 —— 空串展开后自然不传任何参数。
xcodebuild \
  -project ResumeAI.xcodeproj \
  -scheme ResumeAI \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  $EXTRA_FLAGS \
  build 2>&1 | grep -E "error:|BUILD " || true

APP_PATH=$(find "$HOME/Library/Developer/Xcode/DerivedData" \
             -name "ResumeAI.app" -path "*Release-iphoneos*" 2>/dev/null | head -1)
[ -n "$APP_PATH" ] || { echo "❌ 没找到 Release-iphoneos/ResumeAI.app，编译可能失败了"; exit 1; }

echo "▶︎ 准备输出目录"
mkdir -p "$OUT_DIR"
# ⚠️ 刻意**不清空**整个目录：桌面「包」里还放着别的项目的 ipa，全删会误伤。
# 但本项目自己那个旧包必须先删掉 —— zip 是「更新已有归档」语义，
# 直接对新包名执行会把旧归档里的残留条目（例如上一版有、这一版删掉的 PlugIns）
# 留在包里，打出一个脏包。
rm -f "$OUT_DIR/$IPA_NAME"

echo "▶︎ 打包 IPA"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/Payload"
cp -R "$APP_PATH" "$TMP/Payload/"

# ── ad-hoc 签名 ──
# 为什么要这一步：iOS 内核拒绝执行**完全没有签名**的 Mach-O。
# LiveContainer 是用 dlopen 加载 guest 二进制的（它的文档里写明「patching guest executable」），
# 未签名的二进制 dlopen 会直接失败 —— 表现就是「无法安装」。
# 这是本地 ad-hoc 签名（-s -），不需要任何 Apple 证书。
# ⚠️ 顺序很重要：**先签里面的扩展，再签外层 App**。
# 反过来的话外层签名会失效，而扩展（如分享扩展）没签名 iOS 根本不会加载。
for ext in "$TMP/Payload/ResumeAI.app/PlugIns/"*.appex; do
  [ -e "$ext" ] || continue
  codesign --force --sign - "$ext" 2>/dev/null \
    && echo "   已签名扩展：$(basename "$ext")" \
    || echo "   ⚠️ 扩展签名失败：$(basename "$ext")"
done

codesign --force --sign - "$TMP/Payload/ResumeAI.app" 2>/dev/null \
  && echo "   ad-hoc 签名完成" \
  || echo "   ⚠️ ad-hoc 签名失败（继续打包，但可能装不上）"

( cd "$TMP" && zip -qry "$OUT_DIR/$IPA_NAME" Payload )

echo
echo "✅ 完成"
echo "   位置   $OUT_DIR/$IPA_NAME"
echo "   大小   $(du -h "$OUT_DIR/$IPA_NAME" | cut -f1)"
echo "   架构   $(lipo -info "$TMP/Payload/ResumeAI.app/ResumeAI" | sed 's/.*: //')"
echo "   ID     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TMP/Payload/ResumeAI.app/Info.plist")"
echo "   签名   $(codesign -dv "$TMP/Payload/ResumeAI.app" 2>&1 | head -1)"
echo "   SHA256 $(shasum -a 256 "$OUT_DIR/$IPA_NAME" | cut -c1-40)…"
echo
echo "提醒：真机依赖 Mac 上的后端（默认 http://$(ipconfig getifaddr en0 2>/dev/null || echo '本机IP'):8756）"
echo "      手机需与 Mac 在同一 Wi-Fi；后端启动： cd ../backend && ./run.sh"
