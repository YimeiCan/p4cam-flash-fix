#include "rtp_sender.h"
#include "esp_log.h"
#include <string.h>

#define RTP_MTU 1400

esp_err_t rtp_send_jpeg_frame(rtp_session_t *session, const uint8_t *frame, size_t len)
{
    if (!session || !session->active || !frame || len < 4) return ESP_ERR_INVALID_STATE;
    if (frame[0] != 0xFF || frame[1] != 0xD8) return ESP_ERR_INVALID_ARG;

    const uint8_t *dqt = NULL; size_t dqt_len = 0;
    const uint8_t *sof = NULL; size_t sof_len = 0;
    const uint8_t *scan = NULL; size_t scan_len = 0;
    const uint8_t *p = frame;
    const uint8_t *end = frame + len;
    while (p + 1 < end) {
        if (*p != 0xFF) { p++; continue; }
        while (p < end && *p == 0xFF) p++;
        if (p >= end) break;
        uint8_t marker = *p++;
        if (marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) continue;
        if (p + 2 > end) break;
        size_t seglen = ((size_t)p[0] << 8) | p[1];
        if (seglen < 2 || p + seglen > end) break;
        const uint8_t *body = p + 2;
        size_t blen = seglen - 2;
        if (marker == 0xDB && !dqt) { dqt = body; dqt_len = blen; }
        if (marker == 0xC0 && !sof) { sof = body; sof_len = blen; }
        if (marker == 0xDA) {
            scan = p + seglen;
            const uint8_t *q = scan;
            while (q + 1 < end) {
                if (q[0] == 0xFF && q[1] == 0xD9) break;
                q++;
            }
            scan_len = (size_t)(q - scan);
            break;
        }
        p += seglen;
    }
    if (!sof || sof_len < 6 || !scan || scan_len < 1) return ESP_ERR_INVALID_ARG;

    unsigned height = ((unsigned)sof[1] << 8) | sof[2];
    unsigned width = ((unsigned)sof[3] << 8) | sof[4];
    if (!width || !height || width > 2040 || height > 2040) return ESP_ERR_INVALID_ARG;
    uint8_t type = 1;
    if (sof_len >= 8 && (sof[7] >> 4) == 2 && (sof[7] & 0x0F) == 2) type = 0;

    uint8_t tables[128];
    memset(tables, 16, sizeof(tables));
    if (dqt && dqt_len >= 65) {
        size_t i = 0, o = 0;
        while (i + 65 <= dqt_len && o + 64 <= sizeof(tables)) {
            if (dqt[i] & 0xF0) break;
            memcpy(tables + o, dqt + i + 1, 64);
            o += 64;
            i += 65;
        }
        if (o == 64) memcpy(tables + 64, tables, 64);
    }

    session->timestamp += 3000;
    size_t off = 0;
    uint8_t pkt[RTP_MTU + 16];
    while (off < scan_len) {
        int first = (off == 0);
        size_t room = RTP_MTU - 12 - 8 - (first ? (4 + 128) : 0);
        size_t n = scan_len - off;
        if (n > room) n = room;
        int last = (off + n) == scan_len;
        pkt[0] = 0x80;
        pkt[1] = (last ? 0x80 : 0x00) | 26;
        pkt[2] = (session->seq >> 8) & 0xFF;
        pkt[3] = session->seq & 0xFF;
        session->seq++;
        pkt[4] = (session->timestamp >> 24) & 0xFF;
        pkt[5] = (session->timestamp >> 16) & 0xFF;
        pkt[6] = (session->timestamp >> 8) & 0xFF;
        pkt[7] = session->timestamp & 0xFF;
        pkt[8] = (session->ssrc >> 24) & 0xFF;
        pkt[9] = (session->ssrc >> 16) & 0xFF;
        pkt[10] = (session->ssrc >> 8) & 0xFF;
        pkt[11] = session->ssrc & 0xFF;
        pkt[12] = 0;
        pkt[13] = (off >> 16) & 0xFF;
        pkt[14] = (off >> 8) & 0xFF;
        pkt[15] = off & 0xFF;
        pkt[16] = type;
        pkt[17] = 128;
        pkt[18] = (uint8_t)(width / 8);
        pkt[19] = (uint8_t)(height / 8);
        size_t hdr = 20;
        if (first) {
            pkt[hdr++] = 0;
            pkt[hdr++] = 0;
            pkt[hdr++] = 0;
            pkt[hdr++] = 128;
            memcpy(pkt + hdr, tables, 128);
            hdr += 128;
        }
        memcpy(pkt + hdr, scan + off, n);
        if (sendto(session->sock_fd, pkt, hdr + n, 0,
                   (struct sockaddr *)&session->dest, sizeof(session->dest)) < 0) {
            return ESP_FAIL;
        }
        off += n;
    }
    return ESP_OK;
}
