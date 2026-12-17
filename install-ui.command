#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
BASE=https://raw.githubusercontent.com/YimeiCan/p4cam-flash-fix/main
EMBED=$(python3 -c '
import re
t=open("main/CMakeLists.txt").read()
m=re.search(r"EMBED_FILES\s+\"([^\"]+)\"", t)
print(m.group(1) if m else "www/index.html")
')
mkdir -p "main/$(dirname "$EMBED")"
echo "网页写入 main/$EMBED"
curl -fsSL "$BASE/index.html" -o "main/$EMBED"
curl -fsSL "$BASE/usb_cam.c" -o main/usb_cam.c
curl -fsSL "$BASE/usb_cam.h" -o main/usb_cam.h
curl -fsSL "$BASE/rtp_jpeg.c" -o main/rtp_jpeg.c
curl -fsSL "$BASE/apply_usb.py" -o /tmp/apply_usb.py
python3 /tmp/apply_usb.py
grep -q "save-source" "main/$EMBED"
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB-C 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
rm -f build/esp-idf/main/index.html.S build/esp-idf/main/CMakeFiles/__idf_main.dir/index.html.S.obj
echo "开始编译并烧录，请不要关窗口..."
idf.py -p "$PORT" build
BIN=build/esp32p4_imx708_poe_cam.bin
if ! grep -a -q "save-source" "$BIN"; then
  echo "固件里还是没有新网页"
  exit 1
fi
idf.py -p "$PORT" flash
echo "烧录完成。用无痕窗口打开原来的地址，页面顶部应是「预览」「配置」。"
