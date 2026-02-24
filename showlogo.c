/*
 * Display NixOS logo on Pixel 8 screen via DRM modeset
 * Static binary, no libdrm dependency — uses raw ioctls
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <stdint.h>
#include <math.h>

/* DRM ioctl definitions (from kernel headers) */
#define DRM_IOCTL_BASE 'd'
#define DRM_IO(nr)        _IO(DRM_IOCTL_BASE, nr)
#define DRM_IOR(nr,type)  _IOR(DRM_IOCTL_BASE, nr, type)
#define DRM_IOW(nr,type)  _IOW(DRM_IOCTL_BASE, nr, type)
#define DRM_IOWR(nr,type) _IOWR(DRM_IOCTL_BASE, nr, type)

struct drm_mode_card_res {
    uint64_t fb_id_ptr, crtc_id_ptr, connector_id_ptr, encoder_id_ptr;
    uint32_t count_fbs, count_crtcs, count_connectors, count_encoders;
    uint32_t min_width, max_width, min_height, max_height;
};

struct drm_mode_modeinfo {
    uint32_t clock;
    uint16_t hdisplay, hsync_start, hsync_end, htotal, hskew;
    uint16_t vdisplay, vsync_start, vsync_end, vtotal, vscan;
    uint32_t vrefresh;
    uint32_t flags;
    uint32_t type;
    char name[32];
};

struct drm_mode_get_connector {
    uint64_t encoders_ptr, modes_ptr, props_ptr, prop_values_ptr;
    uint32_t count_modes, count_props, count_encoders;
    uint32_t encoder_id;
    uint32_t connector_id;
    uint32_t connector_type;
    uint32_t connector_type_id;
    uint32_t connection;
    uint32_t mm_width, mm_height;
    uint32_t subpixel;
    uint32_t pad;
};

struct drm_mode_get_encoder {
    uint32_t encoder_id;
    uint32_t encoder_type;
    uint32_t crtc_id;
    uint32_t possible_crtcs;
    uint32_t possible_clones;
};

struct drm_mode_create_dumb {
    uint32_t height, width, bpp;
    uint32_t flags;
    uint32_t handle, pitch;
    uint64_t size;
};

struct drm_mode_map_dumb {
    uint32_t handle, pad;
    uint64_t offset;
};

struct drm_mode_fb_cmd {
    uint32_t fb_id;
    uint32_t width, height;
    uint32_t pitch;
    uint32_t bpp;
    uint32_t depth;
    uint32_t handle;
};

struct drm_mode_crtc {
    uint64_t set_connectors_ptr;
    uint32_t count_connectors;
    uint32_t crtc_id;
    uint32_t fb_id;
    uint32_t x, y;
    uint32_t gamma_size;
    uint32_t mode_valid;
    struct drm_mode_modeinfo mode;
};

#define DRM_IOCTL_SET_MASTER       DRM_IO(0x1e)
#define DRM_IOCTL_DROP_MASTER      DRM_IO(0x1f)
#define DRM_IOCTL_MODE_GETRESOURCES DRM_IOWR(0xA0, struct drm_mode_card_res)
#define DRM_IOCTL_MODE_GETCRTC     DRM_IOWR(0xA1, struct drm_mode_crtc)
#define DRM_IOCTL_MODE_SETCRTC     DRM_IOWR(0xA2, struct drm_mode_crtc)
#define DRM_IOCTL_MODE_GETENCODER  DRM_IOWR(0xA6, struct drm_mode_get_encoder)
#define DRM_IOCTL_MODE_GETCONNECTOR DRM_IOWR(0xA7, struct drm_mode_get_connector)
#define DRM_IOCTL_MODE_ADDFB       DRM_IOWR(0xAE, struct drm_mode_fb_cmd)
#define DRM_IOCTL_MODE_CREATE_DUMB DRM_IOWR(0xB2, struct drm_mode_create_dumb)
#define DRM_IOCTL_MODE_MAP_DUMB    DRM_IOWR(0xB3, struct drm_mode_map_dumb)

/* NixOS brand colors */
#define NIX_BLUE    0xFF5277C3  /* ARGB */
#define NIX_CYAN    0xFF7EBAE4
#define NIX_BG      0xFF2E3440  /* Nord dark background */
#define WHITE       0xFFFFFFFF

static void pixel(uint32_t *fb, int stride, int x, int y, uint32_t color) {
    fb[y * (stride/4) + x] = color;
}

/* Draw filled circle */
static void circle(uint32_t *fb, int stride, int cx, int cy, int r, uint32_t color) {
    for (int y = cy-r; y <= cy+r; y++)
        for (int x = cx-r; x <= cx+r; x++)
            if ((x-cx)*(x-cx)+(y-cy)*(y-cy) <= r*r)
                pixel(fb, stride, x, y, color);
}

/* Draw filled rectangle */
static void rect(uint32_t *fb, int stride, int x, int y, int w, int h, uint32_t color) {
    for (int j = y; j < y+h; j++)
        for (int i = x; i < x+w; i++)
            pixel(fb, stride, i, j, color);
}

/* Draw the NixOS lambda/snowflake logo (simplified) */
static void draw_nix_logo(uint32_t *fb, int stride, int W, int H) {
    int cx = W/2, cy = H/2 - H/8;  /* Center, slightly above middle */
    int s = W < H ? W/5 : H/8;     /* Scale factor */

    /* Draw 6 arms of the snowflake/lambda pattern */
    /* Each arm is a parallelogram. Simplified as thick lines. */
    double angles[] = {0, 60, 120, 180, 240, 300};
    int thick = s / 5;
    if (thick < 4) thick = 4;
    int len = s;

    for (int a = 0; a < 6; a++) {
        double rad = angles[a] * 3.14159265 / 180.0;
        double dx = cos(rad), dy = sin(rad);
        /* Perpendicular for offset */
        double px = -dy, py = dx;
        int gap = s / 3;  /* Gap from center */

        for (int t = -thick; t <= thick; t++) {
            for (int i = gap; i < gap + len; i++) {
                int x = cx + (int)(dx * i + px * t);
                int y = cy + (int)(dy * i + py * t);
                if (x >= 0 && x < W && y >= 0 && y < H)
                    pixel(fb, stride, x, y, NIX_CYAN);
            }
        }
        /* Second parallel line offset to make the lambda shape */
        double off = thick * 3;
        double ox = px * off, oy = py * off;
        for (int t = -thick; t <= thick; t++) {
            for (int i = gap; i < gap + len; i++) {
                int x = cx + (int)(dx * i + px * t + ox);
                int y = cy + (int)(dy * i + py * t + oy);
                if (x >= 0 && x < W && y >= 0 && y < H)
                    pixel(fb, stride, x, y, NIX_BLUE);
            }
        }
    }

    /* NixOS text below the logo */
    /* We'll just draw a small rectangle as placeholder indicator */
    int ty = cy + s + s/2;
    int tw = s * 2;
    rect(fb, stride, cx - tw/2, ty, tw, thick*2, NIX_CYAN);
}

static void log_serial(const char *msg) {
    int fd = open("/dev/ttyGS0", O_WRONLY | O_NONBLOCK);
    if (fd >= 0) {
        write(fd, msg, strlen(msg));
        write(fd, "\r\n", 2);
        close(fd);
    }
}

int main(void) {
    char buf[256];
    int fd = open("/dev/dri/card0", O_RDWR);
    if (fd < 0) { log_serial("ERR: open card0"); return 1; }

    ioctl(fd, DRM_IOCTL_SET_MASTER, 0);

    /* Get resources — must allocate ALL arrays or second ioctl fails */
    struct drm_mode_card_res res = {0};
    if (ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0) {
        snprintf(buf, sizeof(buf), "ERR: getresources: %s", strerror(errno));
        log_serial(buf); return 1;
    }

    uint32_t *fb_ids = calloc(res.count_fbs + 1, 4);
    uint32_t *crtc_ids = calloc(res.count_crtcs + 1, 4);
    uint32_t *conn_ids = calloc(res.count_connectors + 1, 4);
    uint32_t *enc_ids = calloc(res.count_encoders + 1, 4);
    res.fb_id_ptr = (uint64_t)(uintptr_t)fb_ids;
    res.crtc_id_ptr = (uint64_t)(uintptr_t)crtc_ids;
    res.connector_id_ptr = (uint64_t)(uintptr_t)conn_ids;
    res.encoder_id_ptr = (uint64_t)(uintptr_t)enc_ids;
    ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res);

    snprintf(buf, sizeof(buf), "DRM: %d CRTCs, %d connectors",
             res.count_crtcs, res.count_connectors);
    log_serial(buf);

    /* Find connected connector (DSI-1) */
    uint32_t conn_id = 0;
    struct drm_mode_modeinfo mode = {0};
    for (uint32_t i = 0; i < res.count_connectors; i++) {
        struct drm_mode_get_connector conn = {0};
        conn.connector_id = conn_ids[i];
        ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn);

        if (conn.connection != 1) continue; /* 1 = connected */

        /* Get modes — must allocate all arrays */
        struct drm_mode_modeinfo *modes = calloc(conn.count_modes + 1, sizeof(*modes));
        uint32_t *encoders = calloc(conn.count_encoders + 1, 4);
        uint64_t *props = calloc(conn.count_props + 1, 8);
        uint64_t *prop_vals = calloc(conn.count_props + 1, 8);
        conn.modes_ptr = (uint64_t)(uintptr_t)modes;
        conn.encoders_ptr = (uint64_t)(uintptr_t)encoders;
        conn.props_ptr = (uint64_t)(uintptr_t)props;
        conn.prop_values_ptr = (uint64_t)(uintptr_t)prop_vals;
        ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn);

        snprintf(buf, sizeof(buf), "Connector %d: type=%d, %d modes, encoder=%d",
                 conn.connector_id, conn.connector_type, conn.count_modes, conn.encoder_id);
        log_serial(buf);

        if (conn.count_modes > 0) {
            mode = modes[0]; /* First mode (usually preferred) */
            conn_id = conn.connector_id;
            snprintf(buf, sizeof(buf), "Mode: %dx%d@%dHz (%s)",
                     mode.hdisplay, mode.vdisplay, mode.vrefresh, mode.name);
            log_serial(buf);
        }

        free(modes);
        free(encoders);
        free(props);
        free(prop_vals);
        if (conn_id) break;
    }

    if (!conn_id || !mode.hdisplay) {
        log_serial("ERR: no connected display with modes");
        return 1;
    }

    /* Find CRTC for this connector */
    uint32_t crtc_id = crtc_ids[0]; /* Use first CRTC */

    /* Create dumb buffer */
    struct drm_mode_create_dumb create = {0};
    create.width = mode.hdisplay;
    create.height = mode.vdisplay;
    create.bpp = 32;
    if (ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &create) < 0) {
        snprintf(buf, sizeof(buf), "ERR: create_dumb: %s", strerror(errno));
        log_serial(buf); return 1;
    }
    snprintf(buf, sizeof(buf), "Buffer: %dx%d, pitch=%d, size=%llu, handle=%d",
             create.width, create.height, create.pitch,
             (unsigned long long)create.size, create.handle);
    log_serial(buf);

    /* Add framebuffer */
    struct drm_mode_fb_cmd fb_cmd = {0};
    fb_cmd.width = create.width;
    fb_cmd.height = create.height;
    fb_cmd.pitch = create.pitch;
    fb_cmd.bpp = 32;
    fb_cmd.depth = 24;
    fb_cmd.handle = create.handle;
    if (ioctl(fd, DRM_IOCTL_MODE_ADDFB, &fb_cmd) < 0) {
        snprintf(buf, sizeof(buf), "ERR: addfb: %s", strerror(errno));
        log_serial(buf); return 1;
    }
    snprintf(buf, sizeof(buf), "FB id: %d", fb_cmd.fb_id);
    log_serial(buf);

    /* Map buffer to userspace */
    struct drm_mode_map_dumb map = {0};
    map.handle = create.handle;
    if (ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map) < 0) {
        snprintf(buf, sizeof(buf), "ERR: map_dumb: %s", strerror(errno));
        log_serial(buf); return 1;
    }

    uint32_t *pixels = mmap(NULL, create.size, PROT_READ|PROT_WRITE, MAP_SHARED, fd, map.offset);
    if (pixels == MAP_FAILED) {
        snprintf(buf, sizeof(buf), "ERR: mmap: %s", strerror(errno));
        log_serial(buf); return 1;
    }
    log_serial("Buffer mapped OK");

    /* Fill with NixOS dark background */
    int W = create.width, H = create.height;
    for (int i = 0; i < (int)(create.size/4); i++)
        pixels[i] = NIX_BG;

    /* Draw NixOS logo */
    draw_nix_logo(pixels, create.pitch, W, H);
    log_serial("Logo drawn");

    /* Set CRTC — this is the modeset that lights up the display */
    struct drm_mode_crtc crtc = {0};
    crtc.crtc_id = crtc_id;
    crtc.fb_id = fb_cmd.fb_id;
    crtc.set_connectors_ptr = (uint64_t)(uintptr_t)&conn_id;
    crtc.count_connectors = 1;
    crtc.mode = mode;
    crtc.mode_valid = 1;
    if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &crtc) < 0) {
        snprintf(buf, sizeof(buf), "ERR: setcrtc: %s", strerror(errno));
        log_serial(buf); return 1;
    }
    log_serial("=== Display active! NixOS logo on screen ===");

    /* Keep running (buffer must stay mapped) */
    while (1) sleep(60);
    return 0;
}
