#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
python3 - << 'PY'
from pathlib import Path
p = Path("main/web_server.c")
src = p.read_text()
if "httpd_req_async_handler_begin" in src:
    print("web_server.c 已经改过，跳过")
else:
    key = "static esp_err_t mjpeg_get("
    i = src.find(key)
    if i < 0:
        raise SystemExit("找不到 mjpeg_get")
    b = src.find("{", i)
    depth = 0
    end = None
    for j in range(b, len(src)):
        if src[j] == "{":
            depth += 1
        elif src[j] == "}":
            depth -= 1
            if depth == 0:
                end = j + 1
                break
    if end is None:
        raise SystemExit("mjpeg_get 没有结束")
    new = r'''static void mjpeg_task(void *arg)
{
    httpd_req_t *req = arg;
    httpd_resp_set_type(req, "multipart/x-mixed-replace; boundary=frame");
    uint8_t *buf = heap_caps_malloc(256 * 1024, MALLOC_CAP_SPIRAM);
    if (!buf) {
        httpd_req_async_handler_complete(req);
        vTaskDelete(NULL);
        return;
    }
    uint32_t last_seq = 0;
    while (true) {
        size_t len = 0;
        uint32_t seq = 0;
        if (!stream_get_latest_jpeg(buf, 256 * 1024, &len, &seq) || seq == last_seq) {
            vTaskDelay(pdMS_TO_TICKS(20));
            continue;
        }
        last_seq = seq;
        char part[128];
        int hn = snprintf(part, sizeof(part),
                          "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n",
                          (unsigned)len);
        if (httpd_resp_send_chunk(req, part, hn) != ESP_OK) break;
        if (httpd_resp_send_chunk(req, (const char *)buf, len) != ESP_OK) break;
        if (httpd_resp_send_chunk(req, "\r\n", 2) != ESP_OK) break;
    }
    free(buf);
    httpd_resp_send_chunk(req, NULL, 0);
    httpd_req_async_handler_complete(req);
    vTaskDelete(NULL);
}

static esp_err_t mjpeg_get(httpd_req_t *req)
{
    httpd_req_t *async_req = NULL;
    if (httpd_req_async_handler_begin(req, &async_req) != ESP_OK) {
        return ESP_FAIL;
    }
    if (xTaskCreate(mjpeg_task, "mjpeg", 8192, async_req, 4, NULL) != pdPASS) {
        httpd_req_async_handler_complete(async_req);
        return ESP_FAIL;
    }
    return ESP_OK;
}
'''
    src = src[:i] + new + src[end:]
    p.write_text(src)
    print("已改 web_server.c：预览不再堵住保存")
PY
. /Users/fay/esp/esp-idf-v5.5.5/export.sh
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板，USB 插上后再运行一次"
  exit 1
fi
echo "烧录端口: $PORT"
idf.py -p "$PORT" build flash
echo "烧录完成。重新打开网页，先去掉「自动白平衡」的勾，再点保存。"
