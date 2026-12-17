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
rm -rf managed_components/espressif__usb_host_uvc managed_components/espressif__usb
rm -f dependencies.lock
rm -rf build
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB-C 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
echo "开始编译并烧录。这次会清空旧的编译目录，时间会久一些，请不要关窗口..."
idf.py -p "$PORT" build flash || {
  echo "----- 真正的错误 -----"
  python3 - << 'PY'
from pathlib import Path
logs = sorted(Path("build/log").glob("idf_py_stderr_output_*"), key=lambda p: p.stat().st_mtime)
if not logs:
    raise SystemExit("没有日志")
lines = logs[-1].read_text(errors="replace").splitlines()
idx = None
for i, line in enumerate(lines):
    if "Configuring incomplete" in line or "Failed to run kconfgen" in line or "Missing required kconfig" in line:
        idx = i
if idx is None:
    idx = len(lines) - 1
start = max(0, idx - 50)
print("\n".join(lines[start:idx + 6]))
PY
  exit 1
}
echo "烧录完成。打开网页，配置 → 视频，可以选择板载摄像头或 USB 摄像头。"
