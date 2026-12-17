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
curl -fsSL "$BASE/index.html" -o "main/$EMBED"
python3 - << 'PY'
from pathlib import Path

def once(path, needle, insert, label):
    file = Path(path)
    text = file.read_text()
    if needle in text:
        print(label, "已经有了")
        return
    if insert[0] not in text:
        raise SystemExit(label + " 找不到插入点")
    file.write_text(text.replace(insert[0], insert[1], 1))
    print(label, "ok")

web = Path("main/web_server.c")
src = web.read_text()
helper = '''static int read_form_body(httpd_req_t *req, char *buf, size_t cap)
{
    int need = req->content_len;
    if (need < 0 || need >= (int)cap) {
        return -1;
    }
    int got = 0;
    while (got < need) {
        int r = httpd_req_recv(req, buf + got, need - got);
        if (r == HTTPD_SOCK_ERR_TIMEOUT) {
            continue;
        }
        if (r <= 0) {
            return -1;
        }
        got += r;
    }
    buf[got] = 0;
    return got;
}

'''
old_recv = '''    int r = httpd_req_recv(req, body, sizeof(body) - 1);
    if (r <= 0) {
        return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "body");
    }
    body[r] = 0;
'''
new_recv = '''    int r = read_form_body(req, body, sizeof(body));
    if (r <= 0) {
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\\"ok\\":false,\\"err\\":\\"body\\"}");
    }
'''
if "read_form_body" not in src:
    anchor = "static esp_err_t api_settings_post(httpd_req_t *req)\n"
    if anchor not in src or src.count(old_recv) < 1:
        raise SystemExit("web_server.c 里没找到设置接口")
    src = src.replace(anchor, helper + anchor, 1)
    src = src.replace(old_recv, new_recv)
    web.write_text(src)
    print("网页接口 ok")
else:
    print("网页接口 已经有了")

pipe = Path("main/stream_pipeline.c")
pt = pipe.read_text()
mark = "        if ((frame_i % 12) == 0) {\n            (void)isp_controls_apply(&s_cfg);\n        }\n"
if mark not in pt:
    token = "        frame_i++;\n"
    if token not in pt:
        raise SystemExit("stream_pipeline.c 里没找到帧循环")
    pipe.write_text(pt.replace(token, mark + token, 1))
    print("图像参数保持 ok")
else:
    print("图像参数保持 已经有了")

isp = Path("main/isp_controls.c")
it = isp.read_text()
it2 = it.replace(
    '        ESP_LOGW(TAG, "S_EXT_CTRLS id=0x%lx val=%ld errno=%d",\n'
    '                 (unsigned long)id, (long)value, errno);',
    '        static int warned;\n'
    '        if (warned < 4) {\n'
    '            warned++;\n'
    '            ESP_LOGW(TAG, "S_EXT_CTRLS id=0x%lx val=%ld errno=%d",\n'
    '                     (unsigned long)id, (long)value, errno);\n'
    '        }',
    1,
)
it2 = it2.replace('ESP_LOGI(TAG, "applied bright=', 'ESP_LOGD(TAG, "applied bright=', 1)
if it2 != it:
    isp.write_text(it2)
    print("调节日志 ok")

def set_cfg(path):
    file = Path(path)
    if not file.exists():
        return
    lines = file.read_text().splitlines()
    keys = {
        "CONFIG_HTTPD_MAX_REQ_HDR_LEN": "1024",
        "CONFIG_HTTPD_MAX_URI_LEN": "512",
    }
    out = []
    seen = set()
    for line in lines:
        hit = False
        for key, val in keys.items():
            if line.startswith(key + "=") or line.startswith("# " + key):
                out.append(key + "=" + val)
                seen.add(key)
                hit = True
                break
        if not hit:
            out.append(line)
    for key, val in keys.items():
        if key not in seen:
            out.append(key + "=" + val)
    file.write_text("\n".join(out) + "\n")
    print(path, "请求头已加大")

set_cfg("sdkconfig")
set_cfg("sdkconfig.defaults")
print("补丁完成")
PY
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB-C 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
rm -f build/esp-idf/main/index.html.S build/esp-idf/main/CMakeFiles/__idf_main.dir/index.html.S.obj
echo "开始编译并烧录，请不要关窗口..."
idf.py -p "$PORT" build flash
echo "烧录完成。用无痕窗口打开配置，拖动亮度或预览质量后点保存。应显示「已保存」。"
