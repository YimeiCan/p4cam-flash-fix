#include "usb_cam.h"
#include "rtsp_server.h"
#include "nvs.h"
#include "esp_log.h"
#include "esp_heap_caps.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include "usb/usb_host.h"
#include "usb/uvc_host.h"
#include <string.h>
#include <stdlib.h>

static const char *TAG = "usb_cam";
static const char *NS = "poe_cam";

#define JPEG_CAP (400 * 1024)

static char s_source[8] = "csi";
static char s_state[8] = "off";
static bool s_jpeg = true;
static SemaphoreHandle_t s_mu;
static uint8_t *s_jpeg_buf;
static size_t s_jpeg_len;
static uint32_t s_jpeg_seq;
static volatile bool s_dev_connected;

static void set_state(const char *st)
{
    strncpy(s_state, st, sizeof(s_state) - 1);
    s_state[sizeof(s_state) - 1] = 0;
}

void cam_source_load(void)
{
    nvs_handle_t h;
    if (nvs_open(NS, NVS_READONLY, &h) != ESP_OK) {
        strcpy(s_source, "csi");
        return;
    }
    size_t n = sizeof(s_source);
    if (nvs_get_str(h, "source", s_source, &n) != ESP_OK || (strcmp(s_source, "usb") != 0 && strcmp(s_source, "csi") != 0)) {
        strcpy(s_source, "csi");
    }
    nvs_close(h);
}

bool cam_source_is_usb(void)
{
    return strcmp(s_source, "usb") == 0;
}

const char *cam_source_name(void)
{
    return s_source;
}

esp_err_t cam_source_set(const char *name)
{
    if (!name || (strcmp(name, "usb") != 0 && strcmp(name, "csi") != 0)) {
        return ESP_ERR_INVALID_ARG;
    }
    strncpy(s_source, name, sizeof(s_source) - 1);
    nvs_handle_t h;
    esp_err_t err = nvs_open(NS, NVS_READWRITE, &h);
    if (err != ESP_OK) return err;
    err = nvs_set_str(h, "source", s_source);
    if (err == ESP_OK) err = nvs_commit(h);
    nvs_close(h);
    return err;
}

const char *usb_cam_state(void)
{
    return s_state;
}

bool usb_cam_get_jpeg(uint8_t *dst, size_t cap, size_t *out_len, uint32_t *seq)
{
    if (!s_mu || !s_jpeg_buf || !s_jpeg_len) return false;
    if (xSemaphoreTake(s_mu, pdMS_TO_TICKS(20)) != pdTRUE) return false;
    bool ok = false;
    if (s_jpeg_len && s_jpeg_len <= cap) {
        memcpy(dst, s_jpeg_buf, s_jpeg_len);
        *out_len = s_jpeg_len;
        if (seq) *seq = s_jpeg_seq;
        ok = true;
    }
    xSemaphoreGive(s_mu);
    return ok;
}

static void publish_jpeg(const uint8_t *data, size_t len)
{
    if (!s_jpeg_buf || len < 2 || len > JPEG_CAP) return;
    if (data[0] != 0xFF || data[1] != 0xD8) return;
    if (xSemaphoreTake(s_mu, pdMS_TO_TICKS(10)) != pdTRUE) return;
    memcpy(s_jpeg_buf, data, len);
    s_jpeg_len = len;
    s_jpeg_seq++;
    xSemaphoreGive(s_mu);
}

static bool frame_callback(const uvc_host_frame_t *frame, void *user_ctx)
{
    (void)user_ctx;
    if (!frame || !frame->data || frame->data_len < 4) return true;
    if (s_jpeg) publish_jpeg(frame->data, frame->data_len);
    rtsp_server_feed_h264(frame->data, frame->data_len);
    return true;
}

static void stream_callback(const uvc_host_stream_event_data_t *event, void *user_ctx)
{
    (void)user_ctx;
    switch (event->type) {
    case UVC_HOST_TRANSFER_ERROR:
        ESP_LOGE(TAG, "USB transfer error %d", event->transfer_error.error);
        break;
    case UVC_HOST_DEVICE_DISCONNECTED:
        ESP_LOGW(TAG, "USB camera unplugged");
        s_dev_connected = false;
        set_state("wait");
        uvc_host_stream_close(event->device_disconnected.stream_hdl);
        break;
    case UVC_HOST_FRAME_BUFFER_OVERFLOW:
        ESP_LOGW(TAG, "USB frame overflow");
        break;
    case UVC_HOST_FRAME_BUFFER_UNDERFLOW:
        ESP_LOGW(TAG, "USB frame underflow");
        break;
#ifdef UVC_HOST_SUSPEND_RESUME_API_SUPPORTED
    case UVC_HOST_DEVICE_SUSPENDED:
    case UVC_HOST_DEVICE_RESUMED:
        break;
#endif
    default:
        break;
    }
}

static void usb_lib_task(void *arg)
{
    (void)arg;
    while (1) {
        uint32_t flags;
        usb_host_lib_handle_events(portMAX_DELAY, &flags);
        if (flags & USB_HOST_LIB_EVENT_FLAGS_NO_CLIENTS) usb_host_device_free_all();
    }
}

static int score_fmt(const uvc_host_frame_info_t *f)
{
    if (f->format != UVC_VS_FORMAT_MJPEG && f->format != UVC_VS_FORMAT_H264) return -1000000000;
    int pixels = (int)f->h_res * (int)f->v_res;
    int score = (f->format == UVC_VS_FORMAT_MJPEG) ? 5000000 : 0;
    int diff = pixels - (1280 * 720);
    if (diff < 0) diff = -diff;
    score -= diff / 256;
    if (pixels > 1920 * 1080) score -= 2000000;
    return score;
}

typedef struct {
    uvc_host_frame_info_t *list;
    size_t count;
    uint8_t dev_addr;
    uint8_t stream_index;
} open_args_t;

static void open_task(void *arg)
{
    open_args_t *a = arg;
    int best = 0;
    int best_score = -2000000000;
    for (size_t i = 0; i < a->count; i++) {
        int sc = score_fmt(&a->list[i]);
        ESP_LOGI(TAG, "format %d %ux%u", (int)a->list[i].format, (unsigned)a->list[i].h_res, (unsigned)a->list[i].v_res);
        if (sc > best_score) {
            best_score = sc;
            best = (int)i;
        }
    }
    const uvc_host_frame_info_t *f = &a->list[best];
    s_jpeg = (f->format == UVC_VS_FORMAT_MJPEG);
    rtsp_server_use_jpeg(s_jpeg);
    set_state(s_jpeg ? "mjpeg" : "h264");

    float fps = 15;
    if (f->default_interval) fps = 10000000.0f / (float)f->default_interval;
    if (fps < 1 || fps > 60) fps = 15;

    uvc_host_stream_config_t cfg = {
        .event_cb = stream_callback,
        .frame_cb = frame_callback,
        .usb = {
            .vid = UVC_HOST_ANY_VID,
            .pid = UVC_HOST_ANY_PID,
            .uvc_stream_index = a->stream_index,
        },
        .vs_format = {
            .h_res = f->h_res,
            .v_res = f->v_res,
            .fps = fps,
            .format = f->format,
        },
        .advanced = {
            .number_of_frame_buffers = 3,
            .frame_size = 0,
            .frame_heap_caps = MALLOC_CAP_SPIRAM,
            .number_of_urbs = 3,
            .urb_size = 0,
        },
    };

    ESP_LOGI(TAG, "opening USB camera %ux%u %s", (unsigned)f->h_res, (unsigned)f->v_res, s_jpeg ? "MJPEG" : "H264");
    uvc_host_stream_hdl_t stream = NULL;
    esp_err_t err = uvc_host_stream_open(&cfg, pdMS_TO_TICKS(5000), &stream);
    free(a->list);
    free(a);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "open failed: %s", esp_err_to_name(err));
        set_state("wait");
        vTaskDelete(NULL);
        return;
    }
    s_dev_connected = true;
    uvc_host_stream_start(stream);
    while (s_dev_connected) vTaskDelay(pdMS_TO_TICKS(500));
    vTaskDelete(NULL);
}

static void uvc_event_cb(const uvc_host_driver_event_data_t *event, void *user_ctx)
{
    (void)user_ctx;
    if (event->type != UVC_HOST_DRIVER_EVENT_DEVICE_CONNECTED) return;
    if (event->device_connected.uvc_stream_index != 0) return;
    size_t n = event->device_connected.frame_info_num;
    if (!n || n > 32) return;
    uvc_host_frame_info_t *list = calloc(n, sizeof(*list));
    if (!list) return;
    size_t got = n;
    if (uvc_host_get_frame_list(event->device_connected.dev_addr, 0, (uvc_host_frame_info_t (*)[])list, &got) != ESP_OK || !got) {
        free(list);
        return;
    }
    open_args_t *a = calloc(1, sizeof(*a));
    if (!a) {
        free(list);
        return;
    }
    a->list = list;
    a->count = got;
    a->dev_addr = event->device_connected.dev_addr;
    a->stream_index = 0;
    if (xTaskCreate(open_task, "usb_open", 6144, a, 5, NULL) != pdPASS) {
        free(list);
        free(a);
    }
}

esp_err_t usb_cam_start(void)
{
    set_state("wait");
    s_mu = xSemaphoreCreateMutex();
    s_jpeg_buf = heap_caps_malloc(JPEG_CAP, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!s_mu || !s_jpeg_buf) return ESP_ERR_NO_MEM;

    const usb_host_config_t host_config = {
        .skip_phy_setup = false,
        .intr_flags = ESP_INTR_FLAG_LOWMED,
    };
    ESP_ERROR_CHECK(usb_host_install(&host_config));
    xTaskCreate(usb_lib_task, "usb_lib", 4096, NULL, 15, NULL);

    const uvc_host_driver_config_t drv = {
        .driver_task_stack_size = 4096,
        .driver_task_priority = 16,
        .xCoreID = tskNO_AFFINITY,
        .create_background_task = true,
        .event_cb = uvc_event_cb,
    };
    ESP_ERROR_CHECK(uvc_host_install(&drv));
    ESP_LOGI(TAG, "USB host ready, plug a camera into the USB-A port");
    return ESP_OK;
}

