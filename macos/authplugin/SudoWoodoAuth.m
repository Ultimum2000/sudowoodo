// SudoWoodoAuth.m - macOS authorization plugin: admin prompts (and later the login window) by fingerprint
// on the Synaptics FS7606, using the same userspace driver as the PAM module (fp_bmkt.c).
//
// Mechanisms (used from /Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle):
//   SudoWoodoAuth:finger              runs inside SecurityAgent: shows a small "Touch the sensor" panel
//                                     with "Use Password" and "Cancel", and reads the sensor itself.
//   SudoWoodoAuth:fingerbg,privileged runs in authorizationhost as root: no UI, reads the sensor only.
//
// On a match the print's chip id is looked up in /usr/local/etc/sudowoodo/allowed ("<user> <chip id>",
// root-owned, not group/world writable, same file as pam_sudowoodo). The mapped user's uid goes into the
// "uid" context value and the mechanism returns Allow; authd then checks that user against the rule
// (for example group admin). Anything else returns Deny, so a "k = 1" rule falls through to the normal
// password dialog. Cancel returns UserCanceled and stops the whole request.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <Security/AuthorizationPlugin.h>
#include <Security/AuthorizationTags.h>
#include <os/log.h>
#include <pwd.h>
#include <grp.h>
#include <membership.h>
#include <sys/stat.h>
#include <stdatomic.h>
#include "../fp_bmkt.h"

#define ALLOWED "/usr/local/etc/sudowoodo/allowed"
#define TIMEOUT_S 10.0
#define LOCK_TIMEOUT_S 15.0
#define TRIES 3

static os_log_t LOG;

typedef struct { const AuthorizationCallbacks *cb; } Plugin;

@class SWPanel;
typedef struct Mech {
    Plugin *plugin;
    AuthorizationEngineRef engine;
    int ui;                          // 1 = SecurityAgent panel, 0 = background (privileged)
    int lock;                        // 1 = lock screen unlock (system.login.screensaver)
    _Atomic(fpb_dev *) dev;          // open sensor session, for cancel
    atomic_int stop;                 // 1 = user chose password/cancel, 2 = engine deactivated
    atomic_int finished;             // result already delivered
    void *panel;                     // SWPanel (retained via CFBridgingRetain)
    atomic_int refs;                 // engine + running worker; freed at 0
} Mech;

static void mech_release(Mech *m);

// ---------- allowed file ----------
// Returns the macOS user mapped to this chip id, or NO.
static BOOL lookup_user(const char *chipId, char *user, size_t n) {
    struct stat st;
    if (stat(ALLOWED, &st) || st.st_uid != 0 || (st.st_mode & 022)) {
        os_log_error(LOG, "%{public}s missing or not root-owned/locked down", ALLOWED);
        return NO;
    }
    FILE *f = fopen(ALLOWED, "r"); if (!f) return NO;
    char line[512]; BOOL ok = NO;
    while (!ok && fgets(line, sizeof line, f)) {
        char *h = strchr(line, '#'); if (h) *h = 0;
        char u[128], id[300];
        if (sscanf(line, "%127s %299s", u, id) == 2 && !strcmp(id, chipId)) { strlcpy(user, u, n); ok = YES; }
    }
    fclose(f); return ok;
}
static BOOL any_user_listed(void) {
    FILE *f = fopen(ALLOWED, "r"); if (!f) return NO;
    char line[512]; BOOL ok = NO;
    while (!ok && fgets(line, sizeof line, f)) {
        char *h = strchr(line, '#'); if (h) *h = 0;
        char u[128], id[300]; if (sscanf(line, "%127s %299s", u, id) == 2) ok = YES;
    }
    fclose(f); return ok;
}

// The rule runs as class evaluate-mechanisms (so a miss falls through to the password dialog cleanly),
// which means authd does not check the group itself: only admins are accepted here.
static BOOL is_admin(uid_t uid) {
    struct group *g = getgrnam("admin"); if (!g) return NO;
    uuid_t uu, gu; int member = 0;
    if (mbr_uid_to_uuid(uid, uu) || mbr_gid_to_uuid(g->gr_gid, gu)) return NO;
    if (mbr_check_membership(uu, gu, &member)) return NO;
    return member != 0;
}

// ---------- panel (SecurityAgent only) ----------
@interface SWPanel : NSObject
@property (strong) NSPanel *win;
@property (strong) NSTextField *status;
@property (assign) Mech *mech;
- (instancetype)initWithMech:(Mech *)m title:(NSString *)title;
- (void)setText:(NSString *)t;
- (void)close;
@end

static void finish(Mech *m, AuthorizationResult r, uid_t uid, const char *user);

@implementation SWPanel
- (instancetype)initWithMech:(Mech *)m title:(NSString *)title {
    if (!(self = [super init])) return nil;
    _mech = m;
    NSRect fr = NSMakeRect(0, 0, 360, 170);
    _win = [[NSPanel alloc] initWithContentRect:fr styleMask:NSWindowStyleMaskTitled
                                        backing:NSBackingStoreBuffered defer:NO];
    _win.title = @"SudoWoodo";
    // Above the lock screen's shield window too (legacy screensaver unlock runs this in SecurityAgent).
    _win.level = MAX((NSInteger)CGShieldingWindowLevel() + 1, NSModalPanelWindowLevel + 1);
    _win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _win.hidesOnDeactivate = NO;
    _win.releasedWhenClosed = NO;
    NSView *v = _win.contentView;

    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(20, 92, 56, 56)];
    NSImage *img = [NSImage imageWithSystemSymbolName:@"touchid" accessibilityDescription:@"fingerprint"];
    if (img) { icon.image = img; icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:44 weight:NSFontWeightRegular]; icon.contentTintColor = NSColor.systemPinkColor; }
    [v addSubview:icon];

    NSTextField *head = [NSTextField wrappingLabelWithString:title];
    head.frame = NSMakeRect(88, 110, 252, 40); head.font = [NSFont boldSystemFontOfSize:13];
    [v addSubview:head];
    _status = [NSTextField wrappingLabelWithString:@"Touch the fingerprint sensor"];
    _status.frame = NSMakeRect(88, 70, 252, 36); _status.textColor = NSColor.secondaryLabelColor;
    [v addSubview:_status];

    NSButton *pw = [NSButton buttonWithTitle:@"Use Password" target:self action:@selector(usePassword:)];
    pw.frame = NSMakeRect(130, 16, 120, 30);   // no Return shortcut: a wake key-press must not skip the finger
    [v addSubview:pw];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.frame = NSMakeRect(254, 16, 90, 30); if (!m->lock) cancel.keyEquivalent = @"\e"; else { cancel.hidden = YES; pw.keyEquivalent = @"\e"; }
    [v addSubview:cancel];

    [_win center];
    [NSApp activateIgnoringOtherApps:YES];
    [_win makeKeyAndOrderFront:nil];
    [_win orderFrontRegardless];
    return self;
}
- (void)setText:(NSString *)t { self.status.stringValue = t; }
- (void)close { [self.win orderOut:nil]; [self.win close]; }
- (void)stopWith:(int)why result:(AuthorizationResult)r {
    Mech *m = self.mech;
    int expect = 0;
    if (!atomic_compare_exchange_strong(&m->stop, &expect, why)) return;
    fpb_dev *d = atomic_load(&m->dev); if (d) fpb_cancel(d);
    finish(m, r, 0, NULL);
}
- (void)usePassword:(id)s { os_log(LOG, "user chose password"); [self stopWith:1 result:kAuthorizationResultDeny]; }
- (void)cancel:(id)s { os_log(LOG, "user canceled"); [self stopWith:1 result:kAuthorizationResultUserCanceled]; }
@end

static void mech_release(Mech *m) {
    if (atomic_fetch_sub(&m->refs, 1) != 1) return;
    void *p = m->panel; m->panel = NULL;
    if (p) dispatch_async(dispatch_get_main_queue(), ^{ SWPanel *s = CFBridgingRelease(p); [s close]; });
    free(m);
}

// ---------- result delivery ----------
static void deliver(Mech *m, AuthorizationResult r, uid_t uid, const char *user) {
    const AuthorizationCallbacks *cb = m->plugin->cb;
    if (m->panel) { [(__bridge SWPanel *)m->panel close]; }
    if (atomic_load(&m->stop) == 2) { cb->DidDeactivate(m->engine); return; }
    if (r == kAuthorizationResultAllow) {
        uint32_t u = (uint32_t)uid;
        AuthorizationValue uv = { sizeof u, &u };
        cb->SetContextValue(m->engine, "uid", kAuthorizationContextFlagExtractable, &uv);
        AuthorizationValue nv = { strlen(user), (void *)user };
        cb->SetContextValue(m->engine, kAuthorizationEnvironmentUsername, kAuthorizationContextFlagExtractable, &nv);
    }
    cb->SetResult(m->engine, r);
}
static void finish(Mech *m, AuthorizationResult r, uid_t uid, const char *user) {
    int expect = 0;
    if (!atomic_compare_exchange_strong(&m->finished, &expect, 1)) return;
    char *ucopy = strdup(user ? user : "");
    if (m->ui) {
        dispatch_async(dispatch_get_main_queue(), ^{ deliver(m, r, uid, ucopy); free(ucopy); });
    } else {
        deliver(m, r, uid, ucopy); free(ucopy);
    }
}

static void say(void *ctx, const char *text) {
    Mech *m = ctx; if (!m->panel) return;
    SWPanel *panel = (__bridge SWPanel *)m->panel;     // the block keeps its own reference
    NSString *t = [NSString stringWithUTF8String:text];
    dispatch_async(dispatch_get_main_queue(), ^{ [panel setText:t]; });
}

// ---------- worker ----------
static void run_sensor_inner(Mech *m);
static void run_sensor(Mech *m) { run_sensor_inner(m); mech_release(m); }
static void run_sensor_inner(Mech *m) {
    fpb_dev *d = NULL;
    int r = fpb_open(&d, 0);
    if (r) { os_log(LOG, "sensor not available (%d)", r); say(m, "Sensor not available"); finish(m, kAuthorizationResultDeny, 0, NULL); return; }
    atomic_store(&m->dev, d);
    if (atomic_load(&m->stop)) fpb_cancel(d);
    char chip[300] = {0}; int score = 0;
    r = fpb_identify_s(d, m->lock ? LOCK_TIMEOUT_S : TIMEOUT_S, TRIES, say, m, chip, sizeof chip, &score);
    atomic_store(&m->dev, NULL);
    fpb_close(d);
    if (r == FPB_CANCELED) return;                    // panel/deactivate already delivered the result
    char user[128];
    if (r == FPB_MATCH && lookup_user(chip, user, sizeof user)) {
        struct passwd *pw = getpwnam(user);
        if (pw && !is_admin(pw->pw_uid)) {
            os_log(LOG, "%{public}s is not an administrator", user);
            say(m, "This account is not an administrator");
        } else if (pw) {
            os_log(LOG, "fingerprint accepted for %{public}s (score %d.%02d)", user, score / 100, score % 100);
            finish(m, kAuthorizationResultAllow, pw->pw_uid, user);
            return;
        }
        os_log_error(LOG, "user %{public}s from allowed file does not exist", user);
    } else if (r == FPB_MATCH) {
        os_log(LOG, "print %{public}s is not linked to any account", chip);
        say(m, "This fingerprint is not linked to an account");
    } else {
        os_log(LOG, "no fingerprint accepted (%d)", r);
    }
    finish(m, kAuthorizationResultDeny, 0, NULL);
}

// ---------- plugin interface ----------
static OSStatus PluginDestroy(AuthorizationPluginRef p) { free(p); return errAuthorizationSuccess; }

static OSStatus MechanismCreate(AuthorizationPluginRef p, AuthorizationEngineRef engine,
                                AuthorizationMechanismId mechanismId, AuthorizationMechanismRef *out) {
    Mech *m = calloc(1, sizeof *m);
    if (!m) return errAuthorizationInternal;
    m->plugin = (Plugin *)p; m->engine = engine;
    m->ui = strcmp(mechanismId, "fingerbg") != 0;
    atomic_store(&m->refs, 1);
    *out = m;
    return errAuthorizationSuccess;
}

static NSString *hint_string(Mech *m, const char *key) {
    const AuthorizationValue *v = NULL;
    if (m->plugin->cb->GetHintValue(m->engine, key, &v) != errAuthorizationSuccess || !v || !v->length) return nil;
    return [[NSString alloc] initWithBytes:v->data length:strnlen(v->data, v->length) encoding:NSUTF8StringEncoding];
}
static NSString *prompt_title(Mech *m) {
    NSString *right = hint_string(m, "authorize-right");
    if ([right isEqualToString:@"system.login.screensaver"]) return @"Touch the sensor to unlock";
    const AuthorizationValue *v = NULL;
    NSString *who = nil;
    if (m->plugin->cb->GetHintValue(m->engine, "client-path", &v) == errAuthorizationSuccess && v && v->length) {
        NSString *path = [[NSString alloc] initWithBytes:v->data length:strnlen(v->data, v->length) encoding:NSUTF8StringEncoding];
        who = path.lastPathComponent.stringByDeletingPathExtension;
    }
    return who.length ? [NSString stringWithFormat:@"%@ needs an administrator", who]
                      : @"An administrator is needed";
}

// True when the calling app already collected the password in its own sheet (System Settings on Tahoe
// does this): authd then carries "sheet-uid" in the context and "sheet-context" in the hints.
static BOOL app_sheet_in_use(Mech *m) {
    const AuthorizationValue *v = NULL; AuthorizationContextFlags fl = 0;
    if (m->plugin->cb->GetContextValue(m->engine, "sheet-uid", &fl, &v) == errAuthorizationSuccess && v && v->length) return YES;
    v = NULL;
    if (m->plugin->cb->GetHintValue(m->engine, "sheet-context", &v) == errAuthorizationSuccess && v && v->length) return YES;
    return NO;
}

static OSStatus MechanismInvoke(AuthorizationMechanismRef ref) {
    Mech *m = ref;
    if (app_sheet_in_use(m)) {
        os_log(LOG, "app already asked for the password in its own sheet; leaving it to the password rule");
        m->plugin->cb->SetResult(m->engine, kAuthorizationResultDeny);
        return errAuthorizationSuccess;
    }
    if (!any_user_listed()) { os_log(LOG, "no prints in allowed file"); m->plugin->cb->SetResult(m->engine, kAuthorizationResultDeny); return errAuthorizationSuccess; }
    atomic_fetch_add(&m->refs, 1);                    // held by the worker
    NSString *right = hint_string(m, "authorize-right");
    m->lock = [right isEqualToString:@"system.login.screensaver"];
    os_log(LOG, "invoked for %{public}@ (ui %d)", right ?: @"?", m->ui);
    if (m->ui) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SWPanel *panel = [[SWPanel alloc] initWithMech:m title:prompt_title(m)];
            m->panel = (void *)CFBridgingRetain(panel);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run_sensor(m); });
        });
    } else {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run_sensor(m); });
    }
    return errAuthorizationSuccess;
}

static OSStatus MechanismDeactivate(AuthorizationMechanismRef ref) {
    Mech *m = ref;
    int expect = 0;
    if (atomic_compare_exchange_strong(&m->stop, &expect, 2)) {
        fpb_dev *d = atomic_load(&m->dev); if (d) fpb_cancel(d);
        int f = 0;
        if (atomic_compare_exchange_strong(&m->finished, &f, 1)) {
            if (m->ui) dispatch_async(dispatch_get_main_queue(), ^{ deliver(m, kAuthorizationResultDeny, 0, NULL); });
            else deliver(m, kAuthorizationResultDeny, 0, NULL);   // stop==2 -> DidDeactivate
            return errAuthorizationSuccess;
        }
    }
    m->plugin->cb->DidDeactivate(m->engine);
    return errAuthorizationSuccess;
}

static OSStatus MechanismDestroy(AuthorizationMechanismRef ref) {
    Mech *m = ref;
    fpb_dev *d = atomic_load(&m->dev); if (d) fpb_cancel(d);   // a worker still running ends soon
    mech_release(m);
    return errAuthorizationSuccess;
}

static const AuthorizationPluginInterface kInterface = {
    kAuthorizationPluginInterfaceVersion, PluginDestroy, MechanismCreate, MechanismInvoke,
    MechanismDeactivate, MechanismDestroy
};

extern OSStatus AuthorizationPluginCreate(const AuthorizationCallbacks *callbacks, AuthorizationPluginRef *outPlugin,
                                          const AuthorizationPluginInterface **outPluginInterface) {
    LOG = os_log_create("org.sudowoodo.auth", "plugin");
    Plugin *p = calloc(1, sizeof *p);
    if (!p) return errAuthorizationInternal;
    p->cb = callbacks;
    *outPlugin = p; *outPluginInterface = &kInterface;
#ifdef SUDOWOODO_DEBUG
    os_log(LOG, "SudoWoodoAuth loaded (DEBUG build)");
#else
    os_log(LOG, "SudoWoodoAuth loaded");
#endif
    return errAuthorizationSuccess;
}
