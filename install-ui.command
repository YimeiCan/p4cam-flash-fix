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
echo "烧录端口: $PORT"
echo "开始编译并烧录，第一次会下载 USB 库，请不要关窗口..."
idf.py -p "$PORT" build flash
echo "烧录完成。打开网页，配置 → 视频，可以选择板载摄像头或 USB 摄像头。"
