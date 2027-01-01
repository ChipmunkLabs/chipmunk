/* Child-only resource limits, then exec the fixed reviewed Python harness. */
#include <sys/resource.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

static int bound(int which, rlim_t soft, rlim_t hard) {
    struct rlimit limits = {soft, hard};
    if (setrlimit(which, &limits) != 0) {
        fprintf(stderr, "Could not set isolated process resource limit: %d\n", errno);
        return 0;
    }
    return 1;
}

int main(int argc, char **argv) {
    /* launcher interpreter harness job-root file class method request-id digest */
    if (argc != 9 || argv[1][0] != '/' || argv[2][0] != '/' || argv[3][0] != '/') {
        fputs("Isolated worker invocation outside fixed protocol.\n", stderr); return 125;
    }
    if (!bound(RLIMIT_CPU, 20, 25) || !bound(RLIMIT_FSIZE, 8*1024*1024, 8*1024*1024)
        || !bound(RLIMIT_NOFILE, 128, 128) || !bound(RLIMIT_CORE, 0, 0)
        || !bound(RLIMIT_NPROC, 0, 0)) return 125;
    if (chdir(argv[3]) != 0) return 125;
    char home[4096], tmp[4096];
    int h = snprintf(home, sizeof home, "HOME=%s", argv[3]);
    int t = snprintf(tmp, sizeof tmp, "TMPDIR=%s", argv[3]);
    if (h < 0 || t < 0 || (size_t) h >= sizeof home || (size_t) t >= sizeof tmp) return 125;
    char *const envp[] = {"PATH=/usr/bin:/bin", "LANG=en_US.UTF-8", home, tmp, "NO_COLOR=1", NULL};
    char *const child[] = {argv[1], "-I", "-B", "-S", argv[2], argv[3], argv[4], argv[5], argv[6], argv[7], argv[8], NULL};
    execve(argv[1], child, envp);
    fprintf(stderr, "Bundled isolated Python could not launch: %d\n", errno);
    return 125;
}
