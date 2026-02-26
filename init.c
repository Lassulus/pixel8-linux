/*
 * Custom init for Google Pixel 8 (shiba) - Minimal Linux with USB serial console
 *
 * This replaces the stock Android init as PID 1. It:
 * 1. Mounts essential filesystems (proc, sys, dev, configfs, tmpfs)
 * 2. Disables SELinux enforcement (required for configfs gadget operations)
 * 3. Parses kernel cmdline for module parameters (AOSP-compatible)
 * 4. Loads all vendor kernel modules via multi-pass finit_module
 * 5. Feeds the hardware watchdog (s3c2410_wdt) to prevent reboot
 * 6. Configures USB gadget ACM serial via configfs
 * 7. Creates /dev/ttyGS0 (devtmpfs doesn't auto-create it)
 * 8. Spawns a busybox shell on the gadget serial port
 *
 * The host sees /dev/ttyACM0 and can connect with:
 *   picocom /dev/ttyACM0
 *
 * Build: aarch64-unknown-linux-musl-gcc -static -Os -o init init.c
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <sys/ioctl.h>
#include <sys/sysmacros.h>
#include <sys/mman.h>
#include <stdint.h>
#include <sys/socket.h>
#include <net/if.h>
#include <netinet/in.h>
#include <arpa/inet.h>

/* --- Watchdog --- */
static int wd_fd = -1;

static void feed_watchdog(void) {
    if (wd_fd < 0)
        wd_fd = open("/dev/watchdog", O_WRONLY);
    if (wd_fd >= 0)
        write(wd_fd, "1", 1);
}

/* --- Sysfs/file helpers --- */
static int write_file(const char *path, const char *val) {
    int fd = open(path, O_WRONLY);
    if (fd < 0) return -1;
    write(fd, val, strlen(val));
    close(fd);
    return 0;
}

/* --- Kernel cmdline module option parsing --- */
/* AOSP-compatible: parses "modname.param=value" from /proc/cmdline */
#define MAX_MODS 256
static char cmdline_buf[4096];
static char mod_opts[MAX_MODS][256]; /* [0..127] = name, [128..255] = options */
static int n_mods = 0;

static void parse_cmdline(void) {
    int fd = open("/proc/cmdline", O_RDONLY);
    if (fd < 0) return;
    int n = read(fd, cmdline_buf, sizeof(cmdline_buf) - 1);
    close(fd);
    if (n <= 0) return;
    cmdline_buf[n] = 0;

    char buf[4096];
    memcpy(buf, cmdline_buf, n + 1);
    char *tok = strtok(buf, " \t\n");
    while (tok) {
        char *dot = strchr(tok, '.');
        char *eq = dot ? strchr(dot, '=') : NULL;
        if (dot && eq && dot < eq && dot != tok) {
            int ml = dot - tok;
            char modname[128];
            if (ml < 128) {
                memcpy(modname, tok, ml);
                modname[ml] = 0;
                /* Canonicalize: replace - with _ */
                for (int i = 0; i < ml; i++)
                    if (modname[i] == '-') modname[i] = '_';

                char *param_val = dot + 1; /* "param=value" */

                /* Find or create entry for this module */
                int idx = -1;
                for (int i = 0; i < n_mods; i++)
                    if (strcmp(mod_opts[i], modname) == 0) { idx = i; break; }
                if (idx < 0 && n_mods < MAX_MODS) {
                    idx = n_mods++;
                    strcpy(mod_opts[idx], modname);
                    mod_opts[idx][128] = 0;
                }
                if (idx >= 0) {
                    char *opts = &mod_opts[idx][128];
                    int ol = strlen(opts);
                    if (ol > 0 && ol < 126) { opts[ol] = ' '; ol++; }
                    int pl = strlen(param_val);
                    if (ol + pl < 127) { memcpy(opts + ol, param_val, pl); opts[ol + pl] = 0; }
                }
            }
        }
        tok = strtok(NULL, " \t\n");
    }
}

static const char *get_mod_opts(const char *filename) {
    char canon[128];
    int l = strlen(filename);
    if (l > 3 && strcmp(filename + l - 3, ".ko") == 0) l -= 3;
    if (l > 127) l = 127;
    for (int i = 0; i < l; i++)
        canon[i] = (filename[i] == '-') ? '_' : filename[i];
    canon[l] = 0;

    for (int i = 0; i < n_mods; i++)
        if (strcmp(mod_opts[i], canon) == 0)
            return &mod_opts[i][128];
    return "";
}

/* --- UDC discovery --- */
static int find_udc(char *buf, int sz) {
    DIR *d = opendir("/sys/class/udc");
    if (!d) return -1;
    struct dirent *e;
    while ((e = readdir(d)))
        if (e->d_name[0] != '.') {
            snprintf(buf, sz, "%s", e->d_name);
            closedir(d);
            return 0;
        }
    closedir(d);
    return -1;
}


/* --- Find ttyGS major number from /proc/tty/drivers --- */
static int find_ttyGS_major(void) {
    int fd = open("/proc/tty/drivers", O_RDONLY);
    if (fd < 0) return -1;
    char buf[4096];
    int n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;

    char *line = buf;
    while (line && *line) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = 0;
        if (strstr(line, "ttyGS") || strstr(line, "g_serial")) {
            /* Format: "g_serial             /dev/ttyGS    508 0-7 serial" */
            char *p = strstr(line, "/dev/");
            if (p) {
                p = strchr(p, ' ');
                while (p && *p == ' ') p++;
                if (p) return atoi(p);
            }
        }
        if (nl) *nl = '\n';
        line = nl ? nl + 1 : NULL;
    }
    return -1;
}

int main(void) {
    /* Mount essential filesystems */
    mkdir("/proc", 0755);
    mkdir("/sys", 0755);
    mkdir("/dev", 0755);
    mkdir("/dev/pts", 0755);
    mkdir("/config", 0755);
    mkdir("/tmp", 0755);

    mount("proc", "/proc", "proc", 0, "");
    mount("sysfs", "/sys", "sysfs", 0, "");
    mount("devtmpfs", "/dev", "devtmpfs", 0, "");
    mount("devpts", "/dev/pts", "devpts", 0, "newinstance,ptmxmode=0666");
    symlink("/dev/pts/ptmx", "/dev/ptmx");
    mount("configfs", "/config", "configfs", 0, "");
    mount("tmpfs", "/tmp", "tmpfs", 0, "");

    /* Disable SELinux — required for configfs gadget operations */
    mount("selinuxfs", "/sys/fs/selinux", "selinuxfs", 0, "");
    write_file("/sys/fs/selinux/enforce", "0");

    /* Set firmware loading timeout to 1s (default 60s blocks boot when
       bcmdhd4398.ko requests firmware before /lib/firmware is populated) */
    write_file("/sys/class/firmware/timeout", "1");

    /* Create /vendor/firmware pointing to /lib/firmware.
       Kernel cmdline has firmware_class.path=/vendor/firmware — without this,
       all firmware requests block until timeout. */
    mkdir("/vendor", 0755);
    symlink("/lib/firmware", "/vendor/firmware");

    /* Parse kernel cmdline for module options */
    parse_cmdline();

    /* Load all vendor kernel modules (multi-pass for dependency ordering) */
    int fd = open("/lib/modules/modules.load", O_RDONLY);
    if (fd >= 0) {
        char buf[32768];
        int n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n > 0) {
            buf[n] = 0;
            for (int pass = 0; pass < 5; pass++) {
                int loaded = 0;
                char *line = buf;
                while (line && *line) {
                    char *nl = strchr(line, '\n');
                    if (nl) *nl = 0;
                    if (*line && *line != '#') {
                        char path[256];
                        snprintf(path, sizeof(path), "/lib/modules/%s", line);
                        int mfd = open(path, O_RDONLY);
                        if (mfd >= 0) {
                            const char *opts = get_mod_opts(line);
                            if (syscall(SYS_finit_module, mfd, opts, 0) == 0)
                                loaded++;
                            close(mfd);
                        }
                        feed_watchdog();
                    }
                    if (nl) *nl = '\n';
                    line = nl ? nl + 1 : NULL;
                }
                if (loaded == 0) break;
            }
        }
    }
    feed_watchdog();

    /* Load additional modules not in modules.load (vendor_dlkm touch drivers) */
    {
        static const char *extra_mods[] = {
            "/lib/modules/heatmap.ko",
            "/lib/modules/goog_touch_interface.ko",
            "/lib/modules/goodix_brl_touch.ko",
            NULL
        };
        for (int pass = 0; pass < 3; pass++) {
            int loaded = 0;
            for (int i = 0; extra_mods[i]; i++) {
                int mfd = open(extra_mods[i], O_RDONLY);
                if (mfd >= 0) {
                    if (syscall(SYS_finit_module, mfd, "", 0) == 0)
                        loaded++;
                    close(mfd);
                }
            }
            feed_watchdog();
            if (loaded == 0) break;
        }
    }

    /* Disable touch offload — events go to v4l2 instead of input by default */
    for (int t = 0; t < 10; t++) {
        if (access("/sys/devices/virtual/goog_touch_interface/gti.0/offload_enabled", F_OK) == 0) {
            write_file("/sys/devices/virtual/goog_touch_interface/gti.0/offload_enabled", "0");
            write_file("/sys/devices/virtual/goog_touch_interface/gti.0/v4l2_enabled", "0");
            write_file("/sys/devices/virtual/goog_touch_interface/gti.0/force_active", "1");
            /* Touch offload disabled, events via input subsystem */
            break;
        }
        feed_watchdog();
        usleep(200000);
    }

    /* Wait for UDC (USB Device Controller) to appear */
    char udc[64] = {0};
    for (int t = 0; t < 30; t++) {
        if (!udc[0]) find_udc(udc, sizeof(udc));
        feed_watchdog();
        sleep(1);
    }

    /* Configure USB gadget: ACM serial + NCM network */
    if (udc[0]) {
        mkdir("/config/usb_gadget/g1", 0770);
        write_file("/config/usb_gadget/g1/idVendor", "0x18d1");
        write_file("/config/usb_gadget/g1/idProduct", "0x4ee7");
        mkdir("/config/usb_gadget/g1/strings/0x409", 0770);
        write_file("/config/usb_gadget/g1/strings/0x409/manufacturer", "Pixel8Linux");
        write_file("/config/usb_gadget/g1/strings/0x409/product", "Pixel8");
        mkdir("/config/usb_gadget/g1/configs/b.1", 0770);
        write_file("/config/usb_gadget/g1/configs/b.1/MaxPower", "900");
        mkdir("/config/usb_gadget/g1/configs/b.1/strings/0x409", 0770);

        /* ACM serial function */
        mkdir("/config/usb_gadget/g1/functions/acm.usb0", 0770);
        symlink("/config/usb_gadget/g1/functions/acm.usb0",
                "/config/usb_gadget/g1/configs/b.1/f1");

        /* NCM network function (USB Ethernet) */
        mkdir("/config/usb_gadget/g1/functions/ncm.usb0", 0770);
        symlink("/config/usb_gadget/g1/functions/ncm.usb0",
                "/config/usb_gadget/g1/configs/b.1/f2");

        /* Create /dev/ttyGS0 manually — devtmpfs doesn't auto-create it */
        int gs_major = find_ttyGS_major();
        if (gs_major > 0)
            mknod("/dev/ttyGS0", S_IFCHR | 0666, makedev(gs_major, 0));

        /* Bind gadget to UDC */
        write_file("/config/usb_gadget/g1/UDC", udc);
    }

    /* Create DRM device nodes (devtmpfs doesn't auto-create these either) */
    mkdir("/dev/dri", 0755);
    mknod("/dev/dri/card0", S_IFCHR | 0666, makedev(226, 0));
    mknod("/dev/dri/renderD128", S_IFCHR | 0666, makedev(226, 128));
    mount("debugfs", "/sys/kernel/debug", "debugfs", 0, "");

    /* Force DRM connector detect — panel is in HANDOFF state from bootloader
     * and won't report modes until we trigger a detect cycle */
    write_file("/sys/class/drm/card0-DSI-1/status", "detect");

    feed_watchdog();

    /* Create block device node for userdata partition */
    mknod("/dev/sda34", S_IFBLK | 0660, makedev(259, 18));

    /* Mount root filesystem (userdata partition with NixOS) */
    mkdir("/mnt", 0755);
    if (mount("/dev/sda34", "/mnt", "ext4", 0, "") != 0) {
        /* If NixOS root fails, fall back to busybox shell */
        goto fallback;
    }

    /* Check if NixOS system store paths exist.
     * The profile symlink is absolute (/nix/store/...) so we can't follow it
     * from the initramfs. Check the store directory directly instead. */
    {
        DIR *d = opendir("/mnt/nix/store");
        if (!d) goto fallback;
        int found = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (strstr(e->d_name, "nixos-system-")) { found = 1; break; }
        }
        closedir(d);
        if (!found) goto fallback;
    }

    /* Trace output to /dev/kmsg (kernel log) for debugging */
    int kmsg = open("/dev/kmsg", O_WRONLY);
    #define TRACE(msg) do { if (kmsg >= 0) write(kmsg, "<6>pixel8-init: " msg "\n", sizeof("<6>pixel8-init: " msg "\n")-1); } while(0)

    TRACE("starting switch_root");

    /* Prepare for switch_root to NixOS */
    mkdir("/mnt/proc", 0755);
    mkdir("/mnt/sys", 0755);
    mkdir("/mnt/dev", 0755);
    mkdir("/mnt/dev/pts", 0755);
    mkdir("/mnt/dev/dri", 0755);
    mkdir("/mnt/config", 0755);
    mkdir("/mnt/tmp", 0755);
    mkdir("/mnt/run", 0755);

    mount("/proc", "/mnt/proc", NULL, MS_MOVE, NULL);
    mount("/sys", "/mnt/sys", NULL, MS_MOVE, NULL);
    /* Skip /dev move — will mount tmpfs + mknod after chroot */
    mount("/config", "/mnt/config", NULL, MS_MOVE, NULL);
    mount("/tmp", "/mnt/tmp", NULL, MS_MOVE, NULL);

    TRACE("mounts moved");

    /* /run/current-system symlink needed by NixOS init */
    symlink("/nix/var/nix/profiles/system", "/mnt/run/current-system");

    /* Copy busybox to new root for debug daemon */
    {
        int src = open("/bin/busybox", O_RDONLY);
        if (src >= 0) {
            mkdir("/mnt/bin", 0755);
            int dst = open("/mnt/bin/busybox", O_WRONLY|O_CREAT|O_TRUNC, 0755);
            if (dst >= 0) {
                char buf[4096];
                ssize_t n;
                while ((n = read(src, buf, sizeof(buf))) > 0)
                    write(dst, buf, n);
                close(dst);
            }
            close(src);
            /* Create /bin/sh symlink */
            symlink("busybox", "/mnt/bin/sh");
        }
    }

    feed_watchdog();

    /* switch_root for initramfs/rootfs */
    chdir("/mnt");
    if (mount("/mnt", "/", NULL, MS_MOVE, NULL) != 0)
        TRACE("MS_MOVE failed!");
    chroot(".");
    chdir("/");

    TRACE("chroot done");

    /* Re-create /vendor/firmware symlink after chroot (needed for wifi firmware loading) */
    mkdir("/vendor", 0755);
    symlink("/lib/firmware", "/vendor/firmware");

    /* Set up usb0 networking */
    {
        for (int t = 0; t < 10; t++) {
            struct stat st;
            if (stat("/sys/class/net/usb0", &st) == 0) break;
            feed_watchdog();
            sleep(1);
        }
        int sock = socket(AF_INET, SOCK_DGRAM, 0);
        if (sock >= 0) {
            struct ifreq ifr;
            memset(&ifr, 0, sizeof(ifr));
            strncpy(ifr.ifr_name, "usb0", IFNAMSIZ);
            struct sockaddr_in *addr = (struct sockaddr_in *)&ifr.ifr_addr;
            addr->sin_family = AF_INET;
            addr->sin_addr.s_addr = htonl(0xAC102A01); /* 172.16.42.1 */
            ioctl(sock, SIOCSIFADDR, &ifr);
            addr->sin_addr.s_addr = htonl(0xFFFFFF00);
            ioctl(sock, SIOCSIFNETMASK, &ifr);
            ioctl(sock, SIOCGIFFLAGS, &ifr);
            ifr.ifr_flags |= IFF_UP | IFF_RUNNING;
            ioctl(sock, SIOCSIFFLAGS, &ifr);
            close(sock);
            TRACE("usb0 configured: 172.16.42.1/24");
        }
    }

    /* Mount tmpfs on /dev and populate with device nodes.
     * The kernel's devtmpfs can't be re-mounted after switch_root
     * (not in /proc/filesystems). systemd requires /dev to be a
     * proper mount point or it tries to mount devtmpfs and freezes.
     * Using tmpfs satisfies systemd's check. */
    mount("tmpfs", "/dev", "tmpfs", MS_NOSUID | MS_STRICTATIME,
          "mode=0755,size=4m");
    /* Essential device nodes */
    mknod("/dev/null", S_IFCHR | 0666, makedev(1, 3));
    mknod("/dev/zero", S_IFCHR | 0666, makedev(1, 5));
    mknod("/dev/full", S_IFCHR | 0666, makedev(1, 7));
    mknod("/dev/random", S_IFCHR | 0666, makedev(1, 8));
    mknod("/dev/urandom", S_IFCHR | 0666, makedev(1, 9));
    mknod("/dev/console", S_IFCHR | 0600, makedev(5, 1));
    mknod("/dev/tty", S_IFCHR | 0666, makedev(5, 0));
    mknod("/dev/kmsg", S_IFCHR | 0644, makedev(1, 11));
    mknod("/dev/watchdog", S_IFCHR | 0600, makedev(10, 130));
    mknod("/dev/watchdog0", S_IFCHR | 0600, makedev(10, 130));
    /* USB gadget serial */
    {
        int gs_major = find_ttyGS_major();
        if (gs_major > 0)
            mknod("/dev/ttyGS0", S_IFCHR | 0666, makedev(gs_major, 0));
    }
    /* DRM */
    mkdir("/dev/dri", 0755);
    mknod("/dev/dri/card0", S_IFCHR | 0666, makedev(226, 0));
    mknod("/dev/dri/renderD128", S_IFCHR | 0666, makedev(226, 128));
    /* Input devices (touchscreen, buttons) */
    mkdir("/dev/input", 0755);
    mknod("/dev/input/event0", S_IFCHR | 0666, makedev(13, 64));
    mknod("/dev/input/event1", S_IFCHR | 0666, makedev(13, 65));
    mknod("/dev/input/event2", S_IFCHR | 0666, makedev(13, 66));
    mknod("/dev/input/event3", S_IFCHR | 0666, makedev(13, 67));
    /* Block device for rootfs */
    mknod("/dev/sda34", S_IFBLK | 0660, makedev(259, 18));
    /* devpts for pty support */
    mkdir("/dev/pts", 0755);
    mount("devpts", "/dev/pts", "devpts", 0, "newinstance,ptmxmode=0666");
    symlink("/dev/pts/ptmx", "/dev/ptmx");
    /* /dev/shm for shared memory */
    mkdir("/dev/shm", 01777);
    /* Symlinks */
    symlink("/proc/self/fd", "/dev/fd");
    symlink("/proc/self/fd/0", "/dev/stdin");
    symlink("/proc/self/fd/1", "/dev/stdout");
    symlink("/proc/self/fd/2", "/dev/stderr");

    TRACE("tmpfs /dev mounted with device nodes");

    /* Mount tmpfs on /run — systemd requires this */
    mkdir("/run", 0755);
    mount("tmpfs", "/run", "tmpfs", MS_NOSUID | MS_NODEV | MS_STRICTATIME,
          "mode=0755,size=25%");
    symlink("/nix/var/nix/profiles/system", "/run/current-system");
    /* /run/keys for NixOS activation (ramfs mount from mounts.sh) */
    mkdir("/run/keys", 0750);
    mount("ramfs", "/run/keys", "ramfs", MS_NOSUID | MS_NODEV, "mode=750");

    feed_watchdog();

    /* Redirect console to ttyGS0 for NixOS init output */
    {
        int gs = open("/dev/ttyGS0", O_RDWR | O_NOCTTY);
        if (gs >= 0) {
            dup2(gs, 1);
            dup2(gs, 2);
            /* DON'T set stdin to ttyGS0 — keep as /dev/null
             * to avoid systemd terminal ioctl issues */
            if (gs > 2) close(gs);
            TRACE("stdout/stderr redirected to ttyGS0");
        }
    }

    /* Fork a debug daemon BEFORE exec'ing NixOS init.
     * Child process:
     *  1. Feeds the hardware watchdog every 5s (keeps phone alive no matter what)
     *  2. Runs a TCP shell on port 4444 (pure C, no external deps)
     *  3. Ignores SIGTERM/SIGHUP/SIGINT so systemd can't kill it
     * Parent continues to exec NixOS init.
     * RuntimeWatchdogSec=0 so systemd won't compete for /dev/watchdog. */
    {
        pid_t daemon = fork();
        if (daemon == 0) {
            /* === Debug daemon child process === */
            setsid();
            signal(SIGTERM, SIG_IGN);
            signal(SIGHUP, SIG_IGN);
            signal(SIGINT, SIG_IGN);
            signal(SIGPIPE, SIG_IGN);

            /* Close watchdog fd — systemd will handle it via RuntimeWatchdogSec */
            if (wd_fd >= 0) { close(wd_fd); wd_fd = -1; }

            /* Log to kmsg */
            int dkmsg = open("/dev/kmsg", O_WRONLY);
            #define DAEMON_LOG(msg) do { if (dkmsg >= 0) write(dkmsg, "<6>debug-daemon: " msg "\n", sizeof("<6>debug-daemon: " msg "\n")-1); } while(0)
            DAEMON_LOG("started — TCP shell on :4444 (systemd handles watchdog)");

            /* Detach from console — don't hold ttyGS0 fds */
            int devnull = open("/dev/null", O_RDWR);
            if (devnull >= 0) {
                dup2(devnull, 0);
                dup2(devnull, 1);
                dup2(devnull, 2);
                if (devnull > 2) close(devnull);
            }

            int wd_fd2 = -1; /* daemon does NOT touch watchdog */

            /* Set up TCP shell socket BEFORE entering the main loop */
            int srv = socket(AF_INET, SOCK_STREAM, 0);
            int srv_ok = 0;
            if (srv >= 0) {
                int one = 1;
                setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
                struct sockaddr_in sa;
                memset(&sa, 0, sizeof(sa));
                sa.sin_family = AF_INET;
                sa.sin_port = htons(4444);
                sa.sin_addr.s_addr = INADDR_ANY;
                if (bind(srv, (struct sockaddr *)&sa, sizeof(sa)) == 0 &&
                    listen(srv, 1) == 0) {
                    srv_ok = 1;
                    DAEMON_LOG("TCP shell listening on :4444");
                }
            }

            /* Single-threaded: feed watchdog + accept connections using
             * non-blocking accept with periodic watchdog feeding. */
            if (srv_ok) {
                /* Set socket to non-blocking for accept */
                int flags = fcntl(srv, F_GETFL, 0);
                fcntl(srv, F_SETFL, flags | O_NONBLOCK);
            }

            for (;;) {

                if (srv_ok) {
                    /* Try to accept a connection (non-blocking) */
                    int cl = accept(srv, NULL, NULL);
                    if (cl >= 0) {
                        pid_t sh = fork();
                        if (sh == 0) {
                            close(srv);
                            if (wd_fd >= 0) close(wd_fd);
                            if (wd_fd2 >= 0) close(wd_fd2);
                            dup2(cl, 0);
                            dup2(cl, 1);
                            dup2(cl, 2);
                            close(cl);
                            char *env[] = {
                                "PATH=/run/current-system/sw/bin:/bin",
                                "HOME=/root",
                                "TERM=dumb",
                                NULL
                            };
                            char *bash_argv[] = {"/run/current-system/sw/bin/bash",
                                                 "--noediting", "-i", NULL};
                            execve(bash_argv[0], bash_argv, env);
                            char *sh_argv[] = {"/bin/sh", NULL};
                            execve("/bin/sh", sh_argv, env);
                            _exit(1);
                        }
                        close(cl);
                        /* Don't waitpid — let children run independently.
                         * Reap zombies with WNOHANG. */
                    }
                    /* Reap any finished shell children */
                    while (waitpid(-1, NULL, WNOHANG) > 0) {}
                }
                sleep(5);
            }
        }
        /* Parent: don't wait — daemon runs independently */
    }

    TRACE("debug daemon forked, exec NixOS init");

    /* Close watchdog fd. Daemon already closed its copy.
     * This fully releases the device. NOWAYOUT starts ~60s countdown.
     * systemd must open /dev/watchdog within ~60s (it takes ~5s). */
    feed_watchdog(); /* one last feed */
    if (wd_fd >= 0) { close(wd_fd); wd_fd = -1; }
    TRACE("watchdog released — systemd must open it within 60s");

    {
        char *argv[] = {"/nix/var/nix/profiles/system/init", NULL};
        char *envp[] = {
            "PATH=/run/current-system/sw/bin",
            "HOME=/root",
            "TERM=linux",
            NULL
        };
        execve(argv[0], argv, envp);

        TRACE("NixOS init exec FAILED — entering emergency loop");
        for (;;) {
            sleep(5);
        }
    }

    /* If exec fails, fall through to fallback */
fallback:
    /* Fallback: USB serial console + dropbear SSH (original behavior) */
    feed_watchdog();

    sleep(3);

    /* Configure USB network interface */
    {
        for (int t = 0; t < 10; t++) {
            struct stat st;
            if (stat("/sys/class/net/usb0", &st) == 0) break;
            feed_watchdog();
            sleep(1);
        }
        pid_t net = fork();
        if (net == 0) {
            char *argv[] = {"/bin/ifconfig", "usb0", "172.16.42.1",
                            "netmask", "255.255.255.0", "up", NULL};
            execv("/bin/ifconfig", argv);
            _exit(1);
        }
        waitpid(net, NULL, 0);
    }
    feed_watchdog();

    /* Start dropbear SSH server */
    mkdir("/etc/dropbear", 0700);
    mkdir("/root", 0700);
    {
        struct stat st;
        if (stat("/etc/dropbear/dropbear_ed25519_host_key", &st) != 0) {
            pid_t kg = fork();
            if (kg == 0) {
                char *argv[] = {"/bin/dropbearkey", "-t", "ed25519",
                                "-f", "/etc/dropbear/dropbear_ed25519_host_key", NULL};
                execv("/bin/dropbearkey", argv);
                _exit(1);
            }
            waitpid(kg, NULL, 0);
        }
    }
    {
        pid_t ssh = fork();
        if (ssh == 0) {
            char *argv[] = {"/bin/dropbear", "-F", "-E", "-B",
                            "-r", "/etc/dropbear/dropbear_ed25519_host_key",
                            "-p", "22", NULL};
            execv("/bin/dropbear", argv);
            _exit(1);
        }
    }
    feed_watchdog();

    /* Write welcome banner */
    int tty = open("/dev/ttyGS0", O_RDWR | O_NOCTTY);
    if (tty >= 0) {
        char msg[256];
        int l = snprintf(msg, sizeof(msg),
            "\r\n=== Pixel 8 Linux (fallback) ===\r\n"
            "UDC: %s  ttyGS major: %d\r\n"
            "NixOS boot failed, busybox shell\r\n\r\n", udc, find_ttyGS_major());
        write(tty, msg, l);
        close(tty);
    }

    /* Spawn shell on ttyGS0, respawning on exit */
    while (1) {
        feed_watchdog();
        tty = open("/dev/ttyGS0", O_RDWR);
        if (tty < 0) { sleep(1); continue; }

        pid_t p = fork();
        if (p == 0) {
            setsid();
            ioctl(tty, 0x540E, 1); /* TIOCSCTTY */
            dup2(tty, 0);
            dup2(tty, 1);
            dup2(tty, 2);
            if (tty > 2) close(tty);

            setenv("PATH", "/bin:/sbin:/system/bin", 1);
            setenv("HOME", "/tmp", 1);
            setenv("TERM", "vt100", 1);

            char *argv[] = {"/bin/sh", NULL};
            execv("/bin/sh", argv);
            _exit(1);
        }
        close(tty);

        int status;
        while (waitpid(p, &status, WNOHANG) == 0) {
            feed_watchdog();
            sleep(1);
        }
    }
}
