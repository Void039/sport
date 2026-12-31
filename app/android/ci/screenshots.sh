#!/usr/bin/env bash
# 在模拟器上逐页截图，并导出每页的界面结构（供 ui_check.py 检查点击区域和朗读标签）。
# 用法：screenshots.sh <放安装包的目录> <输出目录>
# 每一页都用启动参数直接打开，不靠点击坐标，所以换屏幕尺寸也能用。
# 这些截图来自模拟器，字体渲染、屏幕形状和刷新率都和真机不同，不能代替真机走查。
set -uo pipefail

APK_DIR="$1"
OUT="$2"
PKG=app.sport.vbt
ACT=sport.app.MainActivity
PAGES="train assess analyze me me/about me/proto me/proto/probe me/proto/walk me/proto/frames me/proto/crash"

mkdir -p "$OUT"
APK="$(ls "$APK_DIR"/*.apk | head -n 1)"
adb install -r "$APK" || { echo "安装失败"; exit 1; }
adb shell wm density | tr -d '\r' > "$OUT/density.txt"
adb shell wm size | tr -d '\r' >> "$OUT/density.txt"

fail=0

# 打开一页，截图并导出界面结构。$1 页面，$2 文件名后缀，$3 额外向上滑动几次（长页面）。
shoot() {
  local page="$1" suffix="$2" swipes="${3:-0}"
  local name="${page//\//-}-$suffix"
  adb shell am force-stop "$PKG"
  adb shell am start -W -n "$PKG/$ACT" --es page "$page" > /dev/null
  sleep 3
  if [ -z "$(adb shell pidof "$PKG" | tr -d '\r')" ]; then
    echo "打开 $page（$suffix）后应用没有在运行"
    fail=1
    return
  fi
  adb exec-out screencap -p > "$OUT/$name.png"
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 && adb exec-out cat /sdcard/ui.xml > "$OUT/$name.xml"
  local i
  for i in $(seq 1 "$swipes"); do
    adb shell input swipe 540 1700 540 500 400
    sleep 1
    adb exec-out screencap -p > "$OUT/$name-$i.png"
    adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 && adb exec-out cat /sdcard/ui.xml > "$OUT/$name-$i.xml"
  done
}

for night in no yes; do
  adb shell cmd uimode night "$night" > /dev/null
  mode=light
  [ "$night" = yes ] && mode=dark
  for scale in 1.0 1.3; do
    adb shell settings put system font_scale "$scale"
    for page in $PAGES; do
      swipes=0
      [ "$page" = me/proto/probe ] && swipes=2
      [ "$page" = me/proto/walk ] && swipes=4
      shoot "$page" "$mode-x$scale" "$swipes"
    done
  done
done

# 横屏看两页，确认内容不被截断。
adb shell cmd uimode night no > /dev/null
adb shell settings put system font_scale 1.0
adb shell settings put system accelerometer_rotation 0
adb shell settings put system user_rotation 1
sleep 2
shoot train landscape 0
shoot me/proto/probe landscape 1
adb shell settings put system user_rotation 0

adb logcat -d -b crash > "$OUT/crash-log.txt" 2> /dev/null || true
echo "截图 $(ls "$OUT"/*.png 2> /dev/null | wc -l) 张"
exit "$fail"
