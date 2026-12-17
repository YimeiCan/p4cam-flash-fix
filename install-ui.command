#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
curl -fsSL "https://raw.githubusercontent.com/YimeiCan/p4cam-flash-fix/main/index.html" -o main/index.html
python3 - << 'PY'
from pathlib import Path
html = Path("main/index.html").read_text()
if "网络摄像机" not in html or "save-image" not in html:
    raise SystemExit("网页没写进去")
print("网页已换成管理页", len(html), "字节")
cmake = Path("main/CMakeLists.txt").read_text()
if "index.html" not in cmake:
    raise SystemExit("CMakeLists.txt 没有嵌入 index.html，不敢改")
web = Path("main/web_server.c")
src = web.read_text()
old = 'httpd_resp_set_type(req, "text/html; charset=utf-8");'
new = 'httpd_resp_set_hdr(req, "Cache-Control", "no-store");\n    ' + old
if old not in src:
    print("缓存头跳过")
elif "no-store" not in src:
    web.write_text(src.replace(old, new, 1))
    print("已禁止浏览器缓存旧页面")
else:
    print("缓存头已经有了")
PY
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
echo "开始编译并烧录，请不要关窗口..."
idf.py -p "$PORT" build flash
echo "烧录完成。浏览器打开摄像头网页，如果还是旧页面，按住 Shift 再刷新一次。"
