// authtest.c - asks authd for one right with UI allowed, like an app's admin prompt would. No sudo.
//   ~/sudowoodo-build/authtest [right]     (default org.sudowoodo.test)
#include <Security/Authorization.h>
#include <stdio.h>
int main(int argc, char **argv) {
    const char *right = argc > 1 ? argv[1] : "org.sudowoodo.test";
    AuthorizationRef a = NULL;
    if (AuthorizationCreate(NULL, NULL, kAuthorizationFlagDefaults, &a)) { puts("AuthorizationCreate failed"); return 2; }
    AuthorizationItem it = { right, 0, NULL, 0 };
    AuthorizationRights rs = { 1, &it };
    printf("asking for %s ...\n", right); fflush(stdout);
    OSStatus s = AuthorizationCopyRights(a, &rs, NULL,
        kAuthorizationFlagInteractionAllowed | kAuthorizationFlagExtendRights, NULL);
    const char *what = s == errAuthorizationSuccess ? "GRANTED" : s == errAuthorizationDenied ? "DENIED"
                     : s == errAuthorizationCanceled ? "CANCELED" : "ERROR";
    printf("result: %s (%d)\n", what, (int)s);
    AuthorizationFree(a, kAuthorizationFlagDestroyRights);
    return s == errAuthorizationSuccess ? 0 : 1;
}
