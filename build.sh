#!/bin/bash
# build.sh — 构建 Ubuntu RDP 客户端 .app
# 用法：
#   ./build.sh           # 构建到 build/
#   ./build.sh install   # 构建并安装到 /Applications
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Ubuntu RDP"
EXECUTABLE="Ubuntu-RDP"
APP_BUNDLE="$APP_NAME.app"
BUILD_DIR="$PROJECT_DIR/build"
APP_PATH="$BUILD_DIR/$APP_BUNDLE"

echo "=== 编译 Swift 源码 ==="
mkdir -p "$BUILD_DIR"

# 编译所有 .swift 文件
# -target 显式声明部署版本：否则二进制会绑定到当前 macOS 版本，与 Info.plist 声明的最低版本不符
swiftc \
    "$PROJECT_DIR"/Sources/*.swift \
    -framework Cocoa \
    -O \
    -target "$(uname -m)-apple-macos14.0" \
    -o "$BUILD_DIR/$EXECUTABLE"

echo "=== 打包 .app ==="
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS"
mkdir -p "$APP_PATH/Contents/Resources"

cp "$BUILD_DIR/$EXECUTABLE" "$APP_PATH/Contents/MacOS/$EXECUTABLE"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/Ubuntu.icns" "$APP_PATH/Contents/Resources/Ubuntu.icns"

chmod +x "$APP_PATH/Contents/MacOS/$EXECUTABLE"

# 打包 FreeRDP 及其依赖到 .app/Contents/Frameworks/
echo ""
echo "=== 打包 FreeRDP 及依赖 ==="
if [ -f "$PROJECT_DIR/bundle_freerdp.sh" ]; then
    bash "$PROJECT_DIR/bundle_freerdp.sh" "$APP_PATH"
else
    echo "⚠️  bundle_freerdp.sh 不存在，跳过 FreeRDP 打包"
fi

# 刷新图标缓存
touch "$APP_PATH"

# 写入构建信息（必须在签名之前改 Info.plist，否则签名会失效）
# 说明：这里只记构建时间。MD5 不能在签名前算——codesign 会改写可执行文件，
# 记录的 MD5 与实际安装后的文件必然不一致；诊断包改为运行时对自身可执行文件现算。
BIN_PATH="$APP_PATH/Contents/MacOS/Ubuntu-RDP"
INFO_PLIST="$APP_PATH/Contents/Info.plist"
if [ -f "$BIN_PATH" ] && [ -f "$INFO_PLIST" ]; then
    BUILD_TIME=$(date "+%Y-%m-%d %H:%M")
    /usr/libexec/PlistBuddy -c "Delete :BuildTime" "$INFO_PLIST" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :BuildTime string $BUILD_TIME" "$INFO_PLIST" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Delete :BuildMD5" "$INFO_PLIST" >/dev/null 2>&1 || true
    echo ""
    echo "=== 构建信息 ==="
    echo "时间: $BUILD_TIME"
fi

# ad-hoc 签名：未签名的 .app 在拷贝/传输后会因签名缺失被 Gatekeeper 判定为“已损坏”
echo ""
echo "=== ad-hoc 签名 ==="
codesign --force --deep --sign - "$APP_PATH" 2>&1 | tail -3 || echo "⚠️  签名失败（不影响本机运行）"

echo ""
echo "=== 构建完成 ✓ ==="
echo "位置: $APP_PATH"
echo ""
echo "运行: open \"$APP_PATH\""
echo "安装到 /Applications: ./build.sh install"

# 可选：安装
if [ "$1" = "install" ]; then
    echo ""
    echo "=== 安装到 /Applications ==="
    rm -rf "/Applications/$APP_BUNDLE"
    cp -R "$APP_PATH" "/Applications/"
    echo "已安装到 /Applications/$APP_BUNDLE"
fi
