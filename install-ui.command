#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
BASE=https://raw.githubusercontent.com/YimeiCan/p4cam-flash-fix/main
curl -fsSL "$BASE/index.html" -o main/index.html
curl -fsSL "$BASE/usb_cam.c" -o main/usb_cam.c
curl -fsSL "$BASE/usb_cam.h" -o main/usb_cam.h
curl -fsSL "$BASE/rtp_jpeg.c" -o main/rtp_jpeg.c
curl -fsSL "$BASE/apply_usb.py" -o /tmp/apply_usb.py
python3 /tmp/apply_usb.py
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB-C 插上后再运行一次"
  exit 1
fi
BIN=$(ls build/*.bin 2>/dev/null | grep -v bootloader | grep -v partition | head -1 || true)
if [ -z "$BIN" ] || ! grep -a -q "网络摄像机" "$BIN"; then
  echo "固件里还没有新网页，开始编译..."
  idf.py build
  BIN=$(ls build/*.bin | grep -v bootloader | grep -v partition | head -1)
fi
if ! grep -a -q "网络摄像机" "$BIN"; then
  echo "编译完的固件里仍然没有新网页。CMake 嵌入的可能不是 main/index.html"
  grep -n "index.html" main/CMakeLists.txt || true
  exit 1
fi
echo "固件已包含新网页: $BIN"
echo "烧录端口: $PORT"
echo "正在切换到新程序分区并烧录..."
idf.py -p "$PORT" erase-otadata flash
echo "烧录完成。用无痕窗口打开原来的地址，页面顶部应是「预览」「配置」。"
