// sudowoodo-fp - command-line fingerprint tool for the FS7606 on macOS. No sudo needed.
//   sudowoodo-fp [-v] identify            touch to see which stored print matches
//   sudowoodo-fp [-v] list                prints stored on the chip
//   sudowoodo-fp [-v] enroll <finger>     e.g. right-index, left-thumb (names as in Ubuntu)
//   sudowoodo-fp [-v] delete <id>         delete one print by its id (from list)
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <pwd.h>
#include "fp_bmkt.h"
#include "registry.h"

static const char *FINGERS[] = { "", "left-thumb", "left-index", "left-middle", "left-ring", "left-little",
                                 "right-thumb", "right-index", "right-middle", "right-ring", "right-little" };
static const char *fname(const char *uid) {          // FP1-YYYYMMDD-<n>-...
    int f = 0; if (sscanf(uid, "FP1-%*8d-%d-", &f) == 1 && f >= 1 && f <= 10) return FINGERS[f]; return "?";
}
static void say(void *ctx, const char *t) { (void)ctx; printf("%s...\n", t); fflush(stdout); }
static void prog(void *ctx, int p) { (void)ctx; printf("  enrolled %d%%\n", p); fflush(stdout); }
static const char *err(int r) {
    switch (r) { case FPB_NOMATCH: return "NO MATCH"; case FPB_TIMEOUT: return "TIMEOUT (no finger)";
    case FPB_NODEV: return "SENSOR NOT AVAILABLE (missing or in use)"; case FPB_FULL: return "CHIP STORAGE FULL";
    case FPB_NOTFOUND: return "NOT FOUND / NO PRINTS STORED"; case FPB_FAILED: return "FAILED";
    case FPB_UNSUPPORTED: return "NOT SUPPORTED BY THIS SENSOR FIRMWARE"; default: return "PROTOCOL ERROR"; }
}

int main(int argc, char **argv) {
    int v = 0, a = 1;
    if (a < argc && !strcmp(argv[a], "-v")) { v = 1; a++; }
    const char *op = a < argc ? argv[a++] : "identify";
    struct passwd *pw = getpwuid(getuid()); const char *user = pw ? pw->pw_name : "user";
    fpb_dev *d; int r = fpb_open(&d, v);
    if (r) { printf("%s\n", err(r)); return 3; }
    int rc = 0;
    if (!strcmp(op, "identify")) {
        char uid[128]; int score = 0;
        r = fpb_identify_s(d, 15, 3, say, NULL, uid, sizeof uid, &score);
        if (r == FPB_MATCH) { printf("MATCH  %s  (%s)  score=%d.%02d\n", uid, fname(uid), score / 100, score % 100); reg_add(uid, user); }
        else { printf("%s\n", err(r)); rc = 1; }
    } else if (!strcmp(op, "list")) {
        // The sensor can't list its prints (0x71 unsupported), so show the host registry + capacity.
        char ids[64][128]; int n = reg_load(ids, 64, user), tot = 0, emp = 0;
        printf("%d known print(s) for %s:\n", n, user);
        for (int k = 0; k < n; k++) printf("  %-13s %s\n", fname(ids[k]), ids[k]);
        if (fpb_capacity(d, &tot, &emp) == 0) printf("sensor storage: %d of %d slots used\n", tot - emp, tot);
        else printf("(sensor can't report its slot count)\n");
    } else if (!strcmp(op, "enroll") && a < argc) {
        int f = 0; for (int k = 1; k <= 10; k++) if (!strcmp(argv[a], FINGERS[k])) f = k;
        if (!f) { printf("unknown finger '%s' (use e.g. right-index, left-thumb)\n", argv[a]); rc = 2; }
        else {
            char uid[128];
            fpb_make_uid(uid, sizeof uid, f, user);
            printf("enrolling %s as %s\n", FINGERS[f], uid);
            r = fpb_enroll(d, uid, 20, say, prog, NULL);
            if (r == FPB_MATCH) reg_add(uid, user);
            if (r == FPB_MATCH) printf("ENROLLED  %s\nTo allow it for sudo, add this line to /usr/local/etc/sudowoodo/allowed:\n  %s %s\n", uid, user, uid);
            else { printf("%s\n", err(r)); rc = 1; }
        }
    } else if (!strcmp(op, "delete") && a < argc) {
        r = fpb_delete(d, 1, argv[a]);                       // libfprint always uses slot 1
        if (r == 1 || r == FPB_NOTFOUND) reg_remove(argv[a], user);
        if (r == 1) printf("DELETED  %s\n", argv[a]); else { printf("%s\n", err(r)); rc = 1; }
    } else { printf("usage: sudowoodo-fp [-v] identify | list | enroll <finger> | delete <id>\n"); rc = 2; }
    fpb_close(d);
    return rc;
}
