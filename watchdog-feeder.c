#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>

int main(void) {
    int fd = open("/dev/watchdog", O_WRONLY);
    if (fd < 0) {
        fprintf(stderr, "watchdog-feeder: /dev/watchdog failed, trying /dev/watchdog0\n");
        fd = open("/dev/watchdog0", O_WRONLY);
    }
    if (fd < 0) {
        perror("watchdog-feeder: open failed");
        /* Sleep to avoid rapid restart loop */
        sleep(5);
        return 1;
    }
    fprintf(stderr, "watchdog-feeder: feeding (fd %d)\n", fd);
    for (;;) {
        write(fd, "1", 1);
        sleep(10);
    }
}
