#!/usr/bin/env python3
import pathlib
import sys

root = pathlib.Path(".")

def must_replace(path, old, new, label):
    file = root / path
    text = file.read_text()
    if new in text:
        print(label, "已经改过")
        return
    if old not in text:
        sys.exit(label + " 没找到原代码，不敢改 " + path)
    file.write_text(text.replace(old, new, 1))
    print(label, "ok")

cmake = root / "main/CMakeLists.txt"
ct = cmake.read_text()
broken = '"app_main.c usb_cam.c rtp_jpeg.c"'
good = '"app_main.c" "usb_cam.c" "rtp_jpeg.c"'
if broken in ct:
    ct = ct.replace(broken, good, 1)
    cmake.write_text(ct)
    print("CMakeLists 已拆开文件名")
elif '"usb_cam.c"' in ct and '"rtp_jpeg.c"' in ct:
    print("CMakeLists 已经有 usb_cam.c")
elif '"app_main.c"' in ct:
    ct = ct.replace('"app_main.c"', good, 1)
    cmake.write_text(ct)
    print("CMakeLists ok")
elif "app_main.c" in ct:
    ct = ct.replace("app_main.c", "app_main.c usb_cam.c rtp_jpeg.c", 1)
    cmake.write_text(ct)
    print("CMakeLists ok")
else:
    sys.exit("CMakeLists.txt 里没有 app_main.c")

yml = root / "main/idf_component.yml"
yt = yml.read_text()
yt = yt.replace('espressif/usb_host_uvc: "2.2.0"', 'espressif/usb_host_uvc: "^2.6.0"')
yt = yt.replace("espressif/usb_host_uvc: '2.2.0'", 'espressif/usb_host_uvc: "^2.6.0"')
if "usb_host_uvc" not in yt:
    if not yt.endswith("\n"):
        yt += "\n"
    yt += '  espressif/usb_host_uvc: "^2.6.0"\n'
yml.write_text(yt)
print("组件 ok")

must_replace(
    "main/app_main.c",
    '#include "web_server.h"\n',
    '#include "web_server.h"\n#include "usb_cam.h"\n',
    "app_main include",
)
must_replace(
    "main/app_main.c",
    "    ESP_ERROR_CHECK(camera_subsystem_init());\n"
    "    ESP_ERROR_CHECK(stream_pipeline_start(&cfg));\n",
    "    cam_source_load();\n"
    "    if (cam_source_is_usb()) {\n"
    "        ESP_LOGI(TAG, \"video source: USB camera\");\n"
    "        ESP_ERROR_CHECK(usb_cam_start());\n"
    "    } else {\n"
    "        ESP_LOGI(TAG, \"video source: onboard IMX708\");\n"
    "        ESP_ERROR_CHECK(camera_subsystem_init());\n"
    "        ESP_ERROR_CHECK(stream_pipeline_start(&cfg));\n"
    "    }\n",
    "app_main source",
)

must_replace(
    "main/rtsp_server.h",
    "void rtsp_server_feed_h264(const uint8_t *data, size_t len);\n",
    "void rtsp_server_feed_h264(const uint8_t *data, size_t len);\n"
    "void rtsp_server_use_jpeg(int on);\n",
    "rtsp header",
)
must_replace(
    "main/rtsp_server.c",
    'static const char *TAG = "rtsp";\n',
    'static const char *TAG = "rtsp";\n'
    "static int s_use_jpeg;\n"
    "void rtsp_server_use_jpeg(int on) { s_use_jpeg = on ? 1 : 0; }\n",
    "rtsp flag",
)
must_replace(
    "main/rtsp_server.c",
    '        const char *sdp =\n'
    '            "v=0\\r\\n"\n'
    '            "o=- 0 0 IN IP4 0.0.0.0\\r\\n"\n'
    '            "s=ESP32-P4 IMX708\\r\\n"\n'
    '            "t=0 0\\r\\n"\n'
    '            "m=video 0 RTP/AVP 96\\r\\n"\n'
    '            "a=rtpmap:96 H264/90000\\r\\n"\n'
    '            "a=fmtp:96 packetization-mode=1\\r\\n"\n'
    '            "a=control:stream\\r\\n";\n',
    '        const char *sdp = s_use_jpeg\n'
    '            ? "v=0\\r\\n"\n'
    '              "o=- 0 0 IN IP4 0.0.0.0\\r\\n"\n'
    '              "s=ESP32-P4 USB\\r\\n"\n'
    '              "t=0 0\\r\\n"\n'
    '              "m=video 0 RTP/AVP 26\\r\\n"\n'
    '              "a=rtpmap:26 JPEG/90000\\r\\n"\n'
    '              "a=control:stream\\r\\n"\n'
    '            : "v=0\\r\\n"\n'
    '              "o=- 0 0 IN IP4 0.0.0.0\\r\\n"\n'
    '              "s=ESP32-P4 IMX708\\r\\n"\n'
    '              "t=0 0\\r\\n"\n'
    '              "m=video 0 RTP/AVP 96\\r\\n"\n'
    '              "a=rtpmap:96 H264/90000\\r\\n"\n'
    '              "a=fmtp:96 packetization-mode=1\\r\\n"\n'
    '              "a=control:stream\\r\\n";\n',
    "rtsp sdp",
)
must_replace(
    "main/rtsp_server.c",
    "        if (len) rtp_send_h264_frame(&s.rtp, send_buf, len);\n",
    "        if (len) {\n"
    "            if (s_use_jpeg) rtp_send_jpeg_frame(&s.rtp, send_buf, len);\n"
    "            else rtp_send_h264_frame(&s.rtp, send_buf, len);\n"
    "        }\n",
    "rtsp send",
)
must_replace(
    "main/rtp_sender.h",
    "esp_err_t rtp_send_h264_frame(rtp_session_t *session, const uint8_t *frame, size_t len);\n",
    "esp_err_t rtp_send_h264_frame(rtp_session_t *session, const uint8_t *frame, size_t len);\n"
    "esp_err_t rtp_send_jpeg_frame(rtp_session_t *session, const uint8_t *frame, size_t len);\n",
    "rtp header",
)
must_replace(
    "main/web_server.c",
    '#include "web_ota.h"\n',
    '#include "web_ota.h"\n#include "usb_cam.h"\n',
    "web include",
)
must_replace(
    "main/web_server.c",
    '    httpd_resp_set_type(req, "text/html; charset=utf-8");\n',
    '    httpd_resp_set_hdr(req, "Cache-Control", "no-store");\n'
    '    httpd_resp_set_type(req, "text/html; charset=utf-8");\n',
    "web cache",
)
must_replace(
    "main/web_server.c",
    "        if (!stream_get_latest_jpeg(buf, 256 * 1024, &len, &seq) || seq == last_seq) {\n",
    "        bool got = cam_source_is_usb()\n"
    "            ? usb_cam_get_jpeg(buf, 400 * 1024, &len, &seq)\n"
    "            : stream_get_latest_jpeg(buf, 400 * 1024, &len, &seq);\n"
    "        if (!got || seq == last_seq) {\n",
    "web preview",
)
must_replace(
    "main/web_server.c",
    "    uint8_t *buf = heap_caps_malloc(256 * 1024, MALLOC_CAP_SPIRAM);\n",
    "    uint8_t *buf = heap_caps_malloc(400 * 1024, MALLOC_CAP_SPIRAM);\n",
    "web buffer",
)
handler = r'''
static esp_err_t api_source_get(httpd_req_t *req)
{
    char buf[160];
    int n = snprintf(buf, sizeof(buf),
                     "{\"source\":\"%s\",\"usb_state\":\"%s\"}",
                     cam_source_name(), usb_cam_state());
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, buf, n);
}

static esp_err_t api_source_post(httpd_req_t *req)
{
    char body[64];
    int r = httpd_req_recv(req, body, sizeof(body) - 1);
    if (r <= 0) {
        return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "body");
    }
    body[r] = 0;
    char src[8] = {0};
    if (!form_get(body, "source", src, sizeof(src)) || cam_source_set(src) != ESP_OK) {
        return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "source");
    }
    httpd_resp_set_type(req, "application/json");
    httpd_resp_sendstr(req, "{\"ok\":true}");
    vTaskDelay(pdMS_TO_TICKS(300));
    esp_restart();
    return ESP_OK;
}

'''
web = (root / "main/web_server.c").read_text()
if "api_source_get" not in web:
    needle = "esp_err_t web_server_start(void)\n"
    if needle not in web:
        sys.exit("web_server.c 里没找到 web_server_start")
    web = web.replace(needle, handler + needle, 1)
    web = web.replace(
        '        {.uri = "/api/wifi/clear", .method = HTTP_POST, .handler = api_wifi_clear},\n',
        '        {.uri = "/api/wifi/clear", .method = HTTP_POST, .handler = api_wifi_clear},\n'
        '        {.uri = "/api/source", .method = HTTP_GET, .handler = api_source_get},\n'
        '        {.uri = "/api/source", .method = HTTP_POST, .handler = api_source_post},\n',
        1,
    )
    (root / "main/web_server.c").write_text(web)
    print("web source ok")
else:
    print("web source 已经有了")
print("补丁完成")

defaults = root / "sdkconfig.defaults"
text = defaults.read_text() if defaults.exists() else ""
lines = []
for line in text.splitlines(True):
    if "USB_HOST_HW_BUFFER_BIAS_IN" in line:
        continue
    lines.append(line)
text = "".join(lines)
if "USB_HOST_CONTROL_TRANSFER_MAX_SIZE" not in text:
    if text and not text.endswith("\n"):
        text += "\n"
    text += "CONFIG_USB_HOST_CONTROL_TRANSFER_MAX_SIZE=2048\n"
defaults.write_text(text)
print("USB 配置已整理")

kpath = root / "main/Kconfig.projbuild"
if kpath.exists():
    names = (
        "ESP_HOSTED_HOST_USB_CDC_ACM_MANIFEST",
        "ESP_HOSTED_HOST_USB_CHERRYUSB_MANIFEST",
        "ESP_HOSTED_HOST_USB_RNDIS_MANIFEST",
    )
    lines = kpath.read_text().splitlines(keepends=True)
    out = []
    i = 0
    removed = 0
    while i < len(lines):
        head = lines[i].strip()
        if head.startswith("config ") and any(name == head.split()[1] for name in names):
            removed += 1
            i += 1
            while i < len(lines):
                nxt = lines[i]
                bare = nxt.strip()
                if bare and not nxt.startswith((" ", "\t", "#")):
                    break
                i += 1
            continue
        out.append(lines[i])
        i += 1
    if removed:
        kpath.write_text("".join(out))
        print("已去掉重复的 USB 配置", removed)
    else:
        print("没有重复的 USB 配置")
else:
    print("没有 Kconfig.projbuild")
