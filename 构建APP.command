#!/bin/bash
# 把 photo-culler 安全打包成可放进「应用程序」、可在程序坞启动的 .app。
set -e
cd "$(dirname "$0")"
SRC="$PWD"
OUTPUT_APP="$SRC/照片筛查器.app"
NAME="PhotoCuller"

echo "── 1/5 查找带 Pillow 的 python3"
PYBIN=""
for p in /usr/local/bin/python3 /opt/homebrew/bin/python3 \
         /Library/Frameworks/Python.framework/Versions/*/bin/python3 \
         "$(command -v python3 2>/dev/null)" /usr/bin/python3; do
  [ -x "$p" ] || continue
  if "$p" -c "import PIL,sys,pathlib; assert sys.version_info[:2]==(3,11) and (pathlib.Path(sys.base_prefix)/'Python').exists()" 2>/dev/null; then PYBIN="$p"; break; fi
done
if [ -z "$PYBIN" ]; then
  echo "   ✗ 没找到安装了 Pillow 的 python3"
  exit 1
fi
echo "   → $PYBIN"

echo "── 2/5 检查图标"
# 图标可能是用户最终确认过的品牌资产；已有文件绝不能在普通构建中重生覆盖。
if [ -f app/AppIcon.icns ]; then
  echo "   → 复用 app/AppIcon.icns"
else
  echo "缺少 AppIcon.icns"; exit 1
fi

echo "── 3/5 编译原生外壳（Pure SwiftUI Liquid Glass）"
# 所有内容先在独立临时目录构建，失败时不会碰现有 App。
mkdir -p "$SRC/.build/ModuleCache"
PC_BUILD_DIR="$(mktemp -d "$SRC/.build/staging.XXXXXX")"
APP="$PC_BUILD_DIR/照片筛查器.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -target arm64-apple-macos26.0 \
       -module-cache-path "$SRC/.build/ModuleCache" \
       -framework Cocoa -framework SwiftUI -framework Photos -framework PhotosUI -framework MapKit -framework Charts \
       app/main.swift app/Glass/Motion.swift app/Studio/Core/*.swift app/Studio/UI/*.swift app/Studio/Views/*.swift \
       -o "$APP/Contents/MacOS/$NAME"

echo "── 3b/5 编译原生视觉预检引擎（Vision + ImageIO + Accelerate）"
swiftc -O -target arm64-apple-macos26.0 \
       -module-cache-path "$SRC/.build/ModuleCache" \
       -framework Foundation -framework ImageIO -framework Vision -framework Accelerate -framework CoreGraphics \
       app/Tools/PhotoInspect.swift \
       -o "$APP/Contents/MacOS/PhotoInspect"
cp "$APP/Contents/MacOS/PhotoInspect" "$SRC/.build/PhotoInspect"

echo "── 4/5 装配内容"
cp server.py "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/culler"
cp culler/*.py "$APP/Contents/Resources/culler/"
swiftc -parse-as-library -O -target arm64-apple-macos26.0 -module-cache-path "$SRC/.build/ModuleCache" app/Tools/TrashFile.swift -o "$APP/Contents/MacOS/TrashFile"
"$PYBIN" -B tools/runtime.py "$APP/Contents"
cp -R app/en.lproj app/zh-Hans.lproj "$APP/Contents/Resources/"
cp PRIVACY.md "$APP/Contents/Resources/"
cp app/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleName</key><string>照片筛查器</string>
  <key>CFBundleDisplayName</key><string>照片筛查器</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>io.github.brainhand-xu.photoculler</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSDesktopFolderUsageDescription</key>
  <string>用于把挑好的照片归类到桌面上的文件夹。</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>用于把挑好的照片归类到「文稿」里的文件夹。</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>用于把挑好的照片归类到「下载」里的文件夹。</string>
  <key>NSPhotoLibraryUsageDescription</key>
  <string>用于读取系统照片、创建工作副本并按您的选择加入相册；仅在确认待删时移除图库项目。</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "── 5/5 签名与替换"
for binary in "$APP"/Contents/MacOS/*; do codesign --force --sign - "$binary"; done
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
touch "$APP"

# 旧 App 先留在同一个临时目录；新 App 移入失败时原样恢复。
if [ -e "$OUTPUT_APP" ]; then
  mv "$OUTPUT_APP" "$PC_BUILD_DIR/previous.app"
fi
if ! mv "$APP" "$OUTPUT_APP"; then
  if [ -e "$PC_BUILD_DIR/previous.app" ]; then
    mv "$PC_BUILD_DIR/previous.app" "$OUTPUT_APP"
  fi
  exit 1
fi
if [ -e "$PC_BUILD_DIR/previous.app" ]; then
  echo "   上一次产物保留于：$PC_BUILD_DIR/previous.app"
else
  rmdir "$PC_BUILD_DIR"
fi

echo
echo "  ✓ 打包完成： $OUTPUT_APP"
echo
