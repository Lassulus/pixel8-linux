/* Wrapper: double-forks a watchdog feeder daemon, then exec's the real init.
 * Usage: watchdog-wrapper <wd_fd> <real-init> [args...]
 *
 * Double-fork makes the feeder an orphan (reparented to PID 1).
 * It won't be in any systemd cgroup, so systemd won't kill it.
 * The feeder ignores all signals except SIGKILL. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>

int main(int argc, char **argv, char **envp) {
    if (argc < 3) return 1;

    int wd_fd = atoi(argv[1]);
    char *init_path = argv[2];

    /* First fork */
    pid_t child = fork();
    if (child == 0) {
        /* First child: fork again and exit immediately */
        setsid();
        pid_t grandchild = fork();
        if (grandchild == 0) {
            /* Grandchild: the actual daemon. Orphaned, reparented to PID 1.
             * Not tracked by systemd since it's not in any service cgroup. */
            signal(SIGTERM, SIG_IGN);
            signal(SIGHUP, SIG_IGN);
            signal(SIGINT, SIG_IGN);
            signal(SIGQUIT, SIG_IGN);
            signal(SIGPIPE, SIG_IGN);
            signal(SIGUSR1, SIG_IGN);
            signal(SIGUSR2, SIG_IGN);
            /* Close all fds except the watchdog */
            for (int fd = 0; fd < 1024; fd++) {
                if (fd != wd_fd) close(fd);
            }
            for (;;) {
                write(wd_fd, "1", 1);
                sleep(5);
            }
            _exit(0);
        }
        _exit(0); /* First child exits, orphaning grandchild */
    }
    /* Parent: wait for first child to exit */
    if (child > 0) waitpid(child, NULL, 0);

    /* Exec the real init */
    execve(init_path, &argv[2], envp);
    perror("execve");
    return 1;
}
