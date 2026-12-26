#include <errno.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char *argv[]) {
    (void)argc;
    char raw_path[PATH_MAX];
    uint32_t raw_size = (uint32_t)sizeof(raw_path);
    if (_NSGetExecutablePath(raw_path, &raw_size) != 0) {
        fprintf(stderr, "loft: unable to resolve executable path\n");
        return 127;
    }

    char resolved_path[PATH_MAX];
    if (realpath(raw_path, resolved_path) == NULL) {
        strncpy(resolved_path, raw_path, sizeof(resolved_path) - 1);
        resolved_path[sizeof(resolved_path) - 1] = '\0';
    }

    char dir_buf[PATH_MAX];
    strncpy(dir_buf, resolved_path, sizeof(dir_buf) - 1);
    dir_buf[sizeof(dir_buf) - 1] = '\0';
    const char *dir = dirname(dir_buf);

    char target_path[PATH_MAX];
    int written = snprintf(target_path, sizeof(target_path), "%s/LoftApp", dir);
    if (written <= 0 || (size_t)written >= sizeof(target_path)) {
        fprintf(stderr, "loft: companion executable path too long\n");
        return 127;
    }

    setenv("LOFT_CLI_DISPATCH", "1", 1);
    execv(target_path, argv);
    fprintf(stderr, "loft: failed to launch companion '%s': %s\n", target_path, strerror(errno));
    return 127;
}
