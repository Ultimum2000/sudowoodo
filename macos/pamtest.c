// pamtest - runs the PAM service "sudowoodo-test" (/etc/pam.d/sudowoodo-test) for the current user.
// Proves the module loads and authenticates WITHOUT touching sudo's own config.
#include <security/pam_appl.h>
#include <security/openpam.h>
#include <stdio.h>
#include <unistd.h>
#include <pwd.h>
int main(void) {
    struct passwd *pw = getpwuid(getuid());
    struct pam_conv conv = { openpam_ttyconv, NULL };
    pam_handle_t *h = NULL;
    int r = pam_start("sudowoodo-test", pw ? pw->pw_name : "nobody", &conv, &h);
    if (r != PAM_SUCCESS) { printf("pam_start failed: %d\n", r); return 2; }
    r = pam_authenticate(h, 0);
    printf("pam_authenticate: %s (%d)\n", r == PAM_SUCCESS ? "SUCCESS" : pam_strerror(h, r), r);
    pam_end(h, r);
    return r == PAM_SUCCESS ? 0 : 1;
}
