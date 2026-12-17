#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"

void cam_source_load(void);
bool cam_source_is_usb(void);
const char *cam_source_name(void);
esp_err_t cam_source_set(const char *name);
const char *usb_cam_state(void);
esp_err_t usb_cam_start(void);
bool usb_cam_get_jpeg(uint8_t *dst, size_t cap, size_t *out_len, uint32_t *seq);
