#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
python3 - << 'PY'
import json
from pathlib import Path
p = Path("main/isp/imx708_tuning.json")
data = json.loads(p.read_text())

def find_node(obj):
    if isinstance(obj, dict):
        if "agc" in obj and "acc" in obj and "awb" in obj:
            return obj
        for value in obj.values():
            found = find_node(value)
            if found:
                return found
    elif isinstance(obj, list):
        for value in obj:
            found = find_node(value)
            if found:
                return found
    return None

ipa = find_node(data)
if ipa is None:
    raise SystemExit("tuning 文件里没有 agc/acc/awb")
acc = ipa["acc"]
ccm = acc["ccm"]
ccm["table"][0]["matrix"] = [
    1.15, -0.10, -0.05,
   -0.08,  1.18, -0.10,
   -0.04, -0.12,  1.16,
]
low = ccm.get("low_luma", {})
low["threshold"] = 90
low["matrix"] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
ccm["low_luma"] = low
agc = ipa["agc"]
la = agc["luma_adjust"]
la["target"] = 150
la["target_low"] = 90
la["target_high"] = 210
agc["anti_flicker"]["ac_freq"] = 50
awb = ipa["awb"]
awb["min_red_gain_step"] = 0.05
awb["min_blue_gain_step"] = 0.05
if "saturation" in acc and acc["saturation"]:
    acc["saturation"][0]["value"] = 112
p.write_text(json.dumps(data, indent=4) + "\n")
print("颜色矩阵已减弱，曝光目标改为 150")
PY
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB-C 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
echo "开始编译并烧录，请不要关窗口..."
idf.py reconfigure
idf.py -p "$PORT" build flash
echo "烧录完成。用无痕窗口重新打开预览。暗部不应再发紫，整体会亮一些。"
