// pam_sudowoodo.c - PAM auth module: sudo (or any PAM service) by fingerprint on the FS7606.
// Use as "auth sufficient /usr/local/lib/pam/pam_sudowoodo.so" in /etc/pam.d/sudo_local:
// a match grants auth; anything else (no match, timeout, no sensor, SSH) falls through to the password.
//
// Allowed prints: /usr/local/etc/sudowoodo/allowed (root-owned, not group/world writable).
//   one line per print:  <macos-user> <on-chip user id>     # '#' starts a comment
// Options (module arguments): tries=N (default 3), timeout=S (default 10), debug
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <syslog.h>
#include <sys/stat.h>
#include "fp_bmkt.h"

#define ALLOWED "/usr/local/etc/sudowoodo/allowed"

static int allowed(const char *user, const char *uid) {
    struct stat st;
    if (stat(ALLOWED, &st) || st.st_uid != 0 || (st.st_mode & 022)) {
        syslog(LOG_AUTH | LOG_WARNING, "pam_sudowoodo: %s missing or not root-owned/locked down", ALLOWED);
        return 0;
    }
    FILE *f = fopen(ALLOWED, "r"); if (!f) return 0;
    char line[512]; int ok = 0;
    while (!ok && fgets(line, sizeof line, f)) {
        char *h = strchr(line, '#'); if (h) *h = 0;
        char u[128], id[300];
        if (sscanf(line, "%127s %299s", u, id) == 2 && !strcmp(u, user) && !strcmp(id, uid)) ok = 1;
    }
    fclose(f); return ok;
}
static int user_listed(const char *user) {
    FILE *f = fopen(ALLOWED, "r"); if (!f) return 0;
    char line[512]; int ok = 0;
    while (!ok && fgets(line, sizeof line, f)) {
        char *h = strchr(line, '#'); if (h) *h = 0;
        char u[128]; if (sscanf(line, "%127s", u) == 1 && !strcmp(u, user)) ok = 1;
    }
    fclose(f); return ok;
}

static void say(void *ctx, const char *text) {
    pam_handle_t *pamh = ctx;
    const struct pam_conv *conv = NULL;
    if (pam_get_item(pamh, PAM_CONV, (const void **)&conv) != PAM_SUCCESS || !conv || !conv->conv) return;
    struct pam_message m = { PAM_TEXT_INFO, text }; const struct pam_message *mp = &m;
    struct pam_response *resp = NULL;
    conv->conv(1, &mp, &resp, conv->appdata_ptr);
    if (resp) { free(resp->resp); free(resp); }
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags;
    int tries = 3, debug = 0; double timeout = 10;
    for (int k = 0; k < argc; k++) {
        if (!strncmp(argv[k], "tries=", 6)) tries = atoi(argv[k] + 6);
        else if (!strncmp(argv[k], "timeout=", 8)) timeout = atof(argv[k] + 8);
        else if (!strcmp(argv[k], "debug")) debug = 1;
    }
    if (tries < 1) tries = 1; if (timeout < 2) timeout = 2;
    if (getenv("SSH_CONNECTION") || getenv("SSH_TTY")) return PAM_IGNORE;   // nobody can touch the sensor remotely

    const char *user = NULL;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || !user) return PAM_IGNORE;
    if (!user_listed(user)) return PAM_IGNORE;

    char uid[300] = {0}; int score = 0;
    int r = fpb_identify(timeout, tries, say, pamh, uid, sizeof uid, &score, debug);
#ifdef SUDOWOODO_DEBUG
    syslog(LOG_AUTH | LOG_NOTICE, "pam_sudowoodo: debug: user %s result %d id %s score %d", user, r, uid[0] ? uid : "-", score);
#endif
    if (r == FPB_MATCH && allowed(user, uid)) {
        syslog(LOG_AUTH | LOG_NOTICE, "pam_sudowoodo: fingerprint accepted for %s (score %d.%02d)", user, score / 100, score % 100);
        return PAM_SUCCESS;
    }
    if (r == FPB_MATCH) { say(pamh, "Fingerprint is not linked to this account"); return PAM_AUTH_ERR; }
    if (r == FPB_NODEV) return PAM_AUTHINFO_UNAVAIL;
    if (r == FPB_NOMATCH) say(pamh, "Fingerprint not recognized");
    return PAM_AUTH_ERR;
}
PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh; (void)flags; (void)argc; (void)argv; return PAM_SUCCESS;
}
