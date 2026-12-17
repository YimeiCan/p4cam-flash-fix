#!/bin/bash
set -e
cd /Users/fay/Projects/esp32p4-imx708-poe-cam
echo "正在写入修复后的编码器..."
cat > main/encoder_manager.h << 'ENDH'
#pragma once
#include <stdint.h>
#include "esp_err.h"

typedef enum {
    ENCODER_TYPE_H264 = 0,
    ENCODER_TYPE_JPEG = 1,
} encoder_type_t;

typedef struct {
    int m2m_fd;
    encoder_type_t type;
    uint8_t *capture_buffer;
    uint32_t capture_buf_size;
    uint8_t *src_scratch;
    uint32_t src_scratch_size;
    uint32_t input_size;
    uint32_t width;
    uint32_t height;
    uint32_t input_pixfmt;
    uint32_t h264_bitrate;
    uint16_t h264_i_period;
    uint8_t h264_min_qp;
    uint8_t h264_max_qp;
} encoder_ctx_t;

esp_err_t encoder_open(encoder_ctx_t *ctx, encoder_type_t type);
esp_err_t encoder_start(encoder_ctx_t *ctx, uint32_t width, uint32_t height, uint32_t in_pixfmt);
esp_err_t encoder_stop(encoder_ctx_t *ctx);
esp_err_t encoder_encode(encoder_ctx_t *ctx, uint8_t *raw_buf, uint32_t raw_len,
                         uint8_t **enc_buf, uint32_t *enc_len);
esp_err_t encoder_set_jpeg_quality(encoder_ctx_t *ctx, int quality);
esp_err_t encoder_set_h264_params(encoder_ctx_t *ctx, uint32_t bitrate, uint16_t gop);
void encoder_close(encoder_ctx_t *ctx);
ENDH
cat > main/encoder_manager.c << 'ENDC'
#include "encoder_manager.h"
#include "esp_log.h"
#include "esp_check.h"
#include "esp_cache.h"
#include "esp_heap_caps.h"
#include "esp_video_device.h"
#include "linux/videodev2.h"
#include "linux/v4l2-controls.h"
#include <string.h>
#include <errno.h>
#include <inttypes.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>

static const char *TAG = "encoder";

static int open_m2m(encoder_type_t type)
{
    const char *dev = (type == ENCODER_TYPE_JPEG) ? ESP_VIDEO_JPEG_DEVICE_NAME : ESP_VIDEO_H264_DEVICE_NAME;
    return open(dev, O_RDWR);
}

static void free_scratch(encoder_ctx_t *ctx)
{
    if (ctx->src_scratch) {
        heap_caps_free(ctx->src_scratch);
        ctx->src_scratch = NULL;
        ctx->src_scratch_size = 0;
    }
}

esp_err_t encoder_open(encoder_ctx_t *ctx, encoder_type_t type)
{
    memset(ctx, 0, sizeof(*ctx));
    ctx->type = type;
    ctx->m2m_fd = open_m2m(type);
    ESP_RETURN_ON_FALSE(ctx->m2m_fd >= 0, ESP_FAIL, TAG, "open m2m");
    struct v4l2_capability cap;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_QUERYCAP, &cap) == 0, ESP_FAIL, TAG, "QUERYCAP");
    ESP_LOGI(TAG, "opened %s (%s)", cap.card, cap.driver);
    return ESP_OK;
}

esp_err_t encoder_start(encoder_ctx_t *ctx, uint32_t width, uint32_t height, uint32_t input_fmt)
{
    uint32_t out_fmt = (ctx->type == ENCODER_TYPE_JPEG) ? V4L2_PIX_FMT_JPEG : V4L2_PIX_FMT_H264;
    if (ctx->width && (ctx->width != width || ctx->height != height)) {
        close(ctx->m2m_fd);
        ctx->m2m_fd = open_m2m(ctx->type);
        ESP_RETURN_ON_FALSE(ctx->m2m_fd >= 0, ESP_FAIL, TAG, "reopen");
    }
    ctx->width = width;
    ctx->height = height;
    ctx->input_pixfmt = input_fmt;

    struct v4l2_format fmt = {
        .type = V4L2_BUF_TYPE_VIDEO_OUTPUT,
        .fmt.pix = { .width = width, .height = height, .pixelformat = input_fmt },
    };
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_S_FMT, &fmt) == 0, ESP_FAIL, TAG, "S_FMT out");
    if (ioctl(ctx->m2m_fd, VIDIOC_G_FMT, &fmt) == 0 && fmt.fmt.pix.sizeimage) {
        ctx->input_size = fmt.fmt.pix.sizeimage;
    } else {
        ctx->input_size = width * height * 3 / 2;
    }

    struct v4l2_requestbuffers req = {
        .count = 1, .type = V4L2_BUF_TYPE_VIDEO_OUTPUT, .memory = V4L2_MEMORY_USERPTR,
    };
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_REQBUFS, &req) == 0, ESP_FAIL, TAG, "REQBUFS out");

    if (ctx->type == ENCODER_TYPE_H264) {
        int i_period = ctx->h264_i_period ? ctx->h264_i_period : 5;
        int bitrate = ctx->h264_bitrate ? ctx->h264_bitrate : 4000000;
        int min_qp = ctx->h264_min_qp ? ctx->h264_min_qp : 20;
        int max_qp = ctx->h264_max_qp ? ctx->h264_max_qp : 38;
        struct v4l2_ext_control ctrls_arr[] = {
            { .id = V4L2_CID_MPEG_VIDEO_H264_I_PERIOD, .value = i_period },
            { .id = V4L2_CID_MPEG_VIDEO_BITRATE, .value = bitrate },
            { .id = V4L2_CID_MPEG_VIDEO_H264_MIN_QP, .value = min_qp },
            { .id = V4L2_CID_MPEG_VIDEO_H264_MAX_QP, .value = max_qp },
        };
        struct v4l2_ext_controls ctrls = {
            .ctrl_class = V4L2_CID_CODEC_CLASS,
            .count = 4,
            .controls = ctrls_arr,
        };
        if (ioctl(ctx->m2m_fd, VIDIOC_S_EXT_CTRLS, &ctrls) != 0) {
            ESP_LOGW(TAG, "H.264 ctrls failed (non-fatal)");
        } else {
            ESP_LOGI(TAG, "H.264 GOP=%d bitrate=%dkbps QP=%d-%d", i_period, bitrate/1000, min_qp, max_qp);
        }
    }

    memset(&fmt, 0, sizeof(fmt));
    fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    fmt.fmt.pix.width = width;
    fmt.fmt.pix.height = height;
    fmt.fmt.pix.pixelformat = out_fmt;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_S_FMT, &fmt) == 0, ESP_FAIL, TAG, "S_FMT cap");

    memset(&req, 0, sizeof(req));
    req.count = 1; req.type = V4L2_BUF_TYPE_VIDEO_CAPTURE; req.memory = V4L2_MEMORY_MMAP;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_REQBUFS, &req) == 0, ESP_FAIL, TAG, "REQBUFS cap");

    struct v4l2_buffer buf = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP, .index = 0 };
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_QUERYBUF, &buf) == 0, ESP_FAIL, TAG, "QUERYBUF");
    ctx->capture_buffer = mmap(NULL, buf.length, PROT_READ | PROT_WRITE, MAP_SHARED, ctx->m2m_fd, buf.m.offset);
    ESP_RETURN_ON_FALSE(ctx->capture_buffer != MAP_FAILED, ESP_FAIL, TAG, "mmap");
    ctx->capture_buf_size = buf.length;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_QBUF, &buf) == 0, ESP_FAIL, TAG, "QBUF");

    int type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_STREAMON, &type) == 0, ESP_FAIL, TAG, "STREAMON cap");
    type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    ESP_RETURN_ON_FALSE(ioctl(ctx->m2m_fd, VIDIOC_STREAMON, &type) == 0, ESP_FAIL, TAG, "STREAMON out");

    /* H.264/JPEG USERPTR rejects the CSI mmap pointer when it is short of the
     * cache-line alignment or the aligned sizeimage. Own the source buffer. */
    free_scratch(ctx);
    size_t align = 64;
    if (esp_cache_get_alignment(MALLOC_CAP_SPIRAM | MALLOC_CAP_CACHE_ALIGNED, &align) != ESP_OK || align < 64) {
        align = 64;
    }
    uint32_t scratch_size = (ctx->input_size + (uint32_t)align - 1) & ~((uint32_t)align - 1);
    ctx->src_scratch = heap_caps_aligned_alloc(align, scratch_size,
                                                MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT | MALLOC_CAP_CACHE_ALIGNED);
    ESP_RETURN_ON_FALSE(ctx->src_scratch, ESP_ERR_NO_MEM, TAG, "src scratch %lu", (unsigned long)scratch_size);
    ctx->src_scratch_size = scratch_size;
    ESP_LOGI(TAG, "src scratch %lu align %lu", (unsigned long)scratch_size, (unsigned long)align);
    return ESP_OK;
}

esp_err_t encoder_stop(encoder_ctx_t *ctx)
{
    int type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    ioctl(ctx->m2m_fd, VIDIOC_STREAMOFF, &type);
    type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    ioctl(ctx->m2m_fd, VIDIOC_STREAMOFF, &type);
    if (ctx->capture_buffer && ctx->capture_buffer != MAP_FAILED) {
        munmap(ctx->capture_buffer, ctx->capture_buf_size);
        ctx->capture_buffer = NULL;
    }
    free_scratch(ctx);
    return ESP_OK;
}

esp_err_t encoder_encode(encoder_ctx_t *ctx, uint8_t *raw_buf, uint32_t raw_len,
                         uint8_t **enc_buf, uint32_t *enc_len)
{
    uint32_t n = ctx->input_size;
    if (raw_len && raw_len < n) {
        n = raw_len;
    }
    if (!ctx->src_scratch || !raw_buf || n == 0 || n > ctx->src_scratch_size) {
        ESP_LOGE(TAG, "bad frame len=%" PRIu32 " need=%" PRIu32 " ptr=%p", raw_len, ctx->input_size, raw_buf);
        return ESP_ERR_INVALID_ARG;
    }

    /* CSI DMA wrote the frame. Drop stale cache lines before the CPU reads it. */
    esp_cache_msync(raw_buf, n, ESP_CACHE_MSYNC_FLAG_DIR_M2C | ESP_CACHE_MSYNC_FLAG_UNALIGNED);
    memcpy(ctx->src_scratch, raw_buf, n);
    if (n < ctx->src_scratch_size) {
        memset(ctx->src_scratch + n, 0, ctx->src_scratch_size - n);
    }
    esp_cache_msync(ctx->src_scratch, ctx->src_scratch_size, ESP_CACHE_MSYNC_FLAG_DIR_C2M);

    struct v4l2_buffer out_buf = {
        .index = 0,
        .type = V4L2_BUF_TYPE_VIDEO_OUTPUT,
        .memory = V4L2_MEMORY_USERPTR,
        .m.userptr = (unsigned long)ctx->src_scratch,
        .length = ctx->src_scratch_size,
        .bytesused = n ? n : ctx->input_size,
    };
    if (ioctl(ctx->m2m_fd, VIDIOC_QBUF, &out_buf) != 0) {
        ESP_LOGE(TAG, "QBUF out errno=%d len=%" PRIu32 " scratch=%p", errno, out_buf.length, ctx->src_scratch);
        return ESP_FAIL;
    }

    struct v4l2_buffer cap_buf = {
        .type = V4L2_BUF_TYPE_VIDEO_CAPTURE,
        .memory = V4L2_MEMORY_MMAP,
    };
    if (ioctl(ctx->m2m_fd, VIDIOC_DQBUF, &cap_buf) != 0) {
        ESP_LOGE(TAG, "DQBUF cap errno=%d", errno);
        struct v4l2_buffer rel = {
            .type = V4L2_BUF_TYPE_VIDEO_OUTPUT,
            .memory = V4L2_MEMORY_USERPTR,
        };
        ioctl(ctx->m2m_fd, VIDIOC_DQBUF, &rel);
        return ESP_FAIL;
    }

    struct v4l2_buffer done_out = {
        .type = V4L2_BUF_TYPE_VIDEO_OUTPUT,
        .memory = V4L2_MEMORY_USERPTR,
    };
    if (ioctl(ctx->m2m_fd, VIDIOC_DQBUF, &done_out) != 0) {
        ESP_LOGW(TAG, "DQBUF out errno=%d", errno);
    }

    *enc_buf = ctx->capture_buffer;
    *enc_len = cap_buf.bytesused;
    return ESP_OK;
}

static esp_err_t set_ext_ctrl(int fd, uint32_t ctrl_class, uint32_t id, int32_t value)
{
    struct v4l2_ext_control control = { .id = id, .value = value };
    struct v4l2_ext_controls controls = {
        .ctrl_class = ctrl_class,
        .count = 1,
        .controls = &control,
    };
    return ioctl(fd, VIDIOC_S_EXT_CTRLS, &controls) == 0 ? ESP_OK : ESP_FAIL;
}

esp_err_t encoder_set_jpeg_quality(encoder_ctx_t *ctx, int quality)
{
    ESP_RETURN_ON_FALSE(ctx && ctx->m2m_fd >= 0 && ctx->type == ENCODER_TYPE_JPEG,
                        ESP_ERR_INVALID_ARG, TAG, "jpeg ctx");
    if (quality < 1) quality = 1;
    if (quality > 100) quality = 100;
    esp_err_t err = set_ext_ctrl(ctx->m2m_fd, V4L2_CID_JPEG_CLASS,
                                 V4L2_CID_JPEG_COMPRESSION_QUALITY, quality);
    if (err == ESP_OK) {
        ESP_LOGI(TAG, "JPEG quality=%d", quality);
    } else {
        ESP_LOGW(TAG, "JPEG quality set failed");
    }
    return err;
}

esp_err_t encoder_set_h264_params(encoder_ctx_t *ctx, uint32_t bitrate, uint16_t gop)
{
    ESP_RETURN_ON_FALSE(ctx && ctx->m2m_fd >= 0 && ctx->type == ENCODER_TYPE_H264,
                        ESP_ERR_INVALID_ARG, TAG, "h264 ctx");
    ctx->h264_bitrate = bitrate;
    ctx->h264_i_period = gop;
    (void)set_ext_ctrl(ctx->m2m_fd, V4L2_CID_CODEC_CLASS, V4L2_CID_MPEG_VIDEO_BITRATE, (int32_t)bitrate);
    (void)set_ext_ctrl(ctx->m2m_fd, V4L2_CID_CODEC_CLASS, V4L2_CID_MPEG_VIDEO_H264_I_PERIOD, (int32_t)gop);
    return ESP_OK;
}

void encoder_close(encoder_ctx_t *ctx)
{
    if (!ctx) return;
    encoder_stop(ctx);
    if (ctx->m2m_fd >= 0) {
        close(ctx->m2m_fd);
        ctx->m2m_fd = -1;
    }
}
ENDC
python3 - << 'ENDPY'
from pathlib import Path
p = Path("main/CMakeLists.txt")
if p.exists():
    t = p.read_text()
    if "esp_mm" not in t and "REQUIRES" in t:
        p.write_text(t.replace("REQUIRES", "REQUIRES esp_mm", 1))
        print("已把 esp_mm 加进 CMakeLists")
    else:
        print("CMakeLists 不用改")
else:
    print("没有 main/CMakeLists.txt")
ENDPY
pick_idf() {
  local d ver
  local -a found=()
  local f
  for f in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" \
           "/Users/fay/Projects/esp32p4-imx708-poe-cam/.vscode/settings.json"; do
    [ -f "$f" ] || continue
    while IFS= read -r d; do
      d="${d%/}"
      [ -f "$d/export.sh" ] && found+=("$d")
    done < <(grep -oE '/[^"'"'"' ]+/esp-idf[^"'"'"' ]*' "$f" 2>/dev/null | sed 's|/export.sh$||')
  done
  local extra
  extra=$(
    { find "$HOME/esp" "$HOME/.espressif" -maxdepth 5 -type f -name export.sh 2>/dev/null
      mdfind 'kMDItemFSName == "export.sh"' 2>/dev/null | grep '/esp-idf' || true
    } | sed 's|/export.sh$||' | awk 'NF && !seen[$0]++'
  )
  while IFS= read -r d; do
    [ -n "$d" ] && found+=("$d")
  done <<< "$extra"
  local best="" best_rank=0
  for d in "${found[@]}"; do
    [ -f "$d/export.sh" ] || continue
    ver=""
    if [ -f "$d/version.txt" ]; then ver=$(head -1 "$d/version.txt"); fi
    if bash -c '. "$1/export.sh" >/tmp/idf-pick.log 2>&1' _ "$d"; then
      local rank=1
      case "$ver$d" in
        *5.5.5*) rank=50 ;;
        *5.5*) rank=40 ;;
        *5.*) rank=20 ;;
      esac
      echo "可用 IDF: $d ${ver:+($ver)}"
      if [ "$rank" -gt "$best_rank" ]; then best="$d"; best_rank=$rank; fi
    else
      echo "跳过（Python 环境没有装好）: $d ${ver:+($ver)}"
    fi
  done
  if [ -z "$best" ]; then
    echo "没有找到能用的 ESP-IDF 5.5。请把下面两行的结果发给我："
    echo "ls -d ~/esp ~/esp/* ~/.espressif ~/.espressif/* 2>/dev/null"
    ls -d "$HOME/esp" "$HOME/esp"/* "$HOME/.espressif" "$HOME/.espressif"/* 2>/dev/null || true
    return 1
  fi
  echo "使用 IDF: $best"
  # shellcheck disable=SC1090
  . "$best/export.sh"
}
pick_idf
PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
if [ -z "$PORT" ]; then
  echo "没找到开发板。请把 USB 线插到 Mac 上，然后重新把这个文件拖进终端再运行一次。"
  exit 1
fi
echo "烧录端口: $PORT"
echo "开始编译并烧录，请不要关窗口，可能要几分钟..."
idf.py -p "$PORT" build flash
echo "烧录完成。手机连热点 CAM-P4-SETUP，浏览器打开 http://192.168.4.1/"
