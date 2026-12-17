#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
python3 - << 'PY'
import json
from pathlib import Path

tuning = Path("main/isp/imx708_tuning.json")
data = json.loads(tuning.read_text())
awb = data["IMX708"]["awb"]
awb["model"] = 0
awb["red_gain_scale"] = 1.0
awb["blue_gain_scale"] = 1.0
awb["min_red_gain_step"] = 0.03
awb["min_blue_gain_step"] = 0.03
# Raspberry Pi IMX708 daylight matrix (5910K). The old single matrix
# boosted blue too hard, so small gain changes jumped between yellow and green.
data["IMX708"]["acc"]["ccm"]["table"] = [{
    "color_temp": 0,
    "matrix": [
        1.56879, -0.42159, -0.14719,
        -0.27275, 1.59354, -0.32079,
        -0.02862, -0.40662, 1.43525,
    ],
}]
agc = data["IMX708"].get("agc", {})
luma = agc.get("luma_adjust")
if isinstance(luma, dict) and "target" in luma:
    luma["target"] = 175
    luma["target_low"] = 80
    luma["target_high"] = 220
agc["mode"] = "low_light_priority"
flicker = agc.get("anti_flicker")
if isinstance(flicker, dict):
    flicker["ac_freq"] = 50
tuning.write_text(json.dumps(data, indent=2) + "\n")
print("曝光目标从 118 调到 175，桌面会更接近手机那张的亮度")

isp = Path("main/isp_controls.c")
src = isp.read_text()
old = """    if (!cfg->awb_enable) {
        (void)set_user_ctrl(V4L2_CID_RED_BALANCE, cfg->red_gain);
        (void)set_user_ctrl(V4L2_CID_BLUE_BALANCE, cfg->blue_gain);
        ESP_LOGI(TAG, "manual WB R=%u B=%u (x0.001)", cfg->red_gain, cfg->blue_gain);
    }
"""
new = """    /* Manual red/blue gains fight the ISP auto white balance and can
     * slam the picture green or cyan. Leave white balance to the IPA. */
    (void)cfg->red_gain;
    (void)cfg->blue_gain;
    ESP_LOGI(TAG, "white balance left on auto");
"""
if old not in src:
    if "white balance left on auto" in src:
        print("isp_controls.c 已经改过")
    else:
        raise SystemExit("isp_controls.c 里没找到手动白平衡那段，不敢改")
else:
    isp.write_text(src.replace(old, new, 1))
    print("已关掉手动红蓝增益，开机后不会再用上次存的 950/1300")
PY
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
rm -rf build/esp-idf/espressif__esp_ipa build/esp-idf/esp_ipa
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
echo "开始编译并烧录，请不要关窗口..."
idf.py -p "$PORT" build flash
echo "烧录完成。重新打开网页，等 15 秒让自动白平衡自己稳住。不要点保存。"
