// fp_bmkt.c - see fp_bmkt.h. Protocol reference: libfprint drivers/synaptics (LGPL), reimplemented.
#include "fp_bmkt.h"
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

// DEBUG build (DEBUG=1 bash build.sh): every USB frame, event and error is written to the unified log
// (subsystem org.sudowoodo, category bmkt), whatever the caller's verbose flag. sudowoodo-diag.sh collects it.
#ifdef SUDOWOODO_DEBUG
#include <os/log.h>
#include <dispatch/dispatch.h>
static os_log_t dbg_log(void) {
    static os_log_t l; static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("org.sudowoodo", "bmkt"); });
    return l;
}
#define DBG(...) os_log(dbg_log(), __VA_ARGS__)
static void hexs(char *out, size_t n, const UInt8 *b, int len) {
    size_t o = 0; out[0] = 0;
    for (int k = 0; k < len && o + 4 < n; k++) o += snprintf(out + o, n - o, "%02x ", b[k]);
}
#else
#define DBG(...) ((void)0)
#endif

#define VID 0x06cb
#define PID 0x00e9
#define CMD_FPS_INIT 0x11
#define CMD_CANCEL 0x41
#define CMD_ENROLL 0x51
#define CMD_ID_USER 0x61
#define CMD_GET_TEMPLATES 0x71
#define CMD_GET_NEXT_QUERY 0x72
#define CMD_DB_CAPACITY 0x74
#define CMD_DEL_USER 0x81
#define CMD_POWER_DOWN 0xa1
#define RSP_INIT_FAIL 0x12
#define RSP_INIT_OK 0x13
#define RSP_ENROLL_READY 0x54
#define RSP_ENROLL_REPORT 0x55
#define RSP_ENROLL_FAIL 0x58
#define RSP_ENROLL_OK 0x59
#define RSP_ID_READY 0x62
#define RSP_ID_FAIL 0x63
#define RSP_ID_OK 0x64
#define RSP_QUERY_FAIL 0x79
#define RSP_TEMPLATES 0x75
#define RSP_QUERY_DONE 0x76
#define RSP_DB_CAPACITY 0x78
#define RSP_GENERAL_ERROR 0xc1
#define RSP_DEL_FAIL 0x82
#define RSP_DEL_OK 0x83
#define RSP_DEL_PROGRESS 0x87
#define ERR_BAD_SCAN 213
#define ERR_NO_MATCH 404
#define ERR_DB_FULL 501
#define ERR_DB_EMPTY 502
#define ERR_NO_RECORD 504
#define RL_MODE CFSTR("org.sudowoodo.fp")

typedef IOUSBInterfaceInterface300 **Intf;
struct fpb_dev {
    Intf i; UInt8 out, in, intr, seq; int verbose; CFRunLoopSourceRef src;
    volatile int done; IOReturn res; UInt32 len; int lastseq; volatile int cancel;
};

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static int errcode(const UInt8 *pl, int n) { return n >= 2 ? (pl[0] << 8 | pl[1]) : -1; }

static io_service_t find_sensor(void) {
    io_iterator_t it = 0; io_service_t svc = 0, s;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &it)) return 0;
    while ((s = IOIteratorNext(it))) {
        int v = 0, p = 0;
        CFTypeRef cv = IORegistryEntryCreateCFProperty(s, CFSTR("idVendor"), kCFAllocatorDefault, 0);
        CFTypeRef cp = IORegistryEntryCreateCFProperty(s, CFSTR("idProduct"), kCFAllocatorDefault, 0);
        if (cv) { CFNumberGetValue(cv, kCFNumberSInt32Type, &v); CFRelease(cv); }
        if (cp) { CFNumberGetValue(cp, kCFNumberSInt32Type, &p); CFRelease(cp); }
        if (v == VID && p == PID && !svc) svc = s; else IOObjectRelease(s);
    }
    IOObjectRelease(it); return svc;
}

static int rd(fpb_dev *d, UInt8 *pl, int *plen) {
    UInt8 b[266]; UInt32 n = sizeof b;
    IOReturn r = (*d->i)->ReadPipeTO(d->i, d->in, b, &n, 1000, 2000);
    if (r) { DBG("bulk read failed: 0x%x", r); (*d->i)->ClearPipeStallBothEnds(d->i, d->in); return -1; }
    if (n < 6 || b[2] != 0xfe) { DBG("bad frame (%u bytes, byte2 0x%02x)", (unsigned)n, n > 2 ? b[2] : 0); return -1; }
    int len = b[5]; if (len > (int)n - 6) len = (int)n - 6;
    if (pl) memcpy(pl, b + 6, len);
    if (plen) *plen = len;
    d->lastseq = b[3];
#ifdef SUDOWOODO_DEBUG
    { char h[3 * 64 + 1]; hexs(h, sizeof h, b + 6, len < 64 ? len : 64);
      DBG("<- seq %u id 0x%02x len %d: %{public}s", b[3], b[4], len, h); }
#endif
    if (d->verbose) { fprintf(stderr, "  <- seq %u id 0x%02x len %d:", b[3], b[4], len);
        for (int k = 0; k < len && k < 12; k++) fprintf(stderr, " %02x", b[6 + k]); fprintf(stderr, "\n"); }
    return b[4];
}
static int cmdp(fpb_dev *d, UInt8 id, const UInt8 *payload, int plen_in, UInt8 *pl, int *plen) {
    UInt8 c[5 + 256] = {0xa7, 0xfe, d->seq++, id, (UInt8)plen_in};
    if (d->seq == 0) d->seq = 1;              // seq 0 is reserved for unsolicited events
    if (plen_in) memcpy(c + 5, payload, plen_in);
    if (d->verbose) fprintf(stderr, "  -> 0x%02x (%d byte payload)\n", id, plen_in);
#ifdef SUDOWOODO_DEBUG
    { char h[3 * 64 + 1]; hexs(h, sizeof h, c + 5, plen_in < 64 ? plen_in : 64);
      DBG("-> seq %u id 0x%02x len %d: %{public}s", c[2], id, plen_in, h); }
#endif
    { IOReturn w = (*d->i)->WritePipeTO(d->i, d->out, c, 5 + plen_in, 1000, 2000);
      if (w) { DBG("bulk write failed: 0x%x", w); return -1; } }
    int r = rd(d, pl, plen);
    // A stale unsolicited event (seq 0, e.g. "finger lifted") can sit in front of the reply:
    // skip it and read again.
    for (int k = 0; k < 4 && r >= 0 && d->lastseq == 0; k++) r = rd(d, pl, plen);
    return r;
}
static int cmd(fpb_dev *d, UInt8 id) { return cmdp(d, id, NULL, 0, NULL, NULL); }
static void int_cb(void *refcon, IOReturn result, void *arg0) {
    fpb_dev *d = refcon; d->res = result; d->len = (UInt32)(uintptr_t)arg0; d->done = 1;
    CFRunLoopStop(CFRunLoopGetCurrent());
}
// Waits for an interrupt with the message-pending bit, then fetches it with the 0xA8 poll.
static int next_event(fpb_dev *d, double secs, UInt8 *pl, int *plen) {
    double end = now() + secs;
    while (now() < end) {
        UInt8 ev[8] = {0}; d->done = 0;
        if ((*d->i)->ReadPipeAsync(d->i, d->intr, ev, sizeof ev, int_cb, d)) return -1;
        // Short slices so fpb_cancel() from another thread is noticed quickly.
        while (!d->done && !d->cancel && now() < end) CFRunLoopRunInMode(RL_MODE, fmin(0.2, end - now()), true);
        if (!d->done) {
            (*d->i)->AbortPipe(d->i, d->intr);
            for (int k = 0; k < 20 && !d->done; k++) CFRunLoopRunInMode(RL_MODE, 0.05, true);
            DBG("no event within %.1f s%{public}s", secs, d->cancel ? " (canceled)" : "");
            return d->cancel ? -3 : -2;
        }
        if (d->res) { DBG("interrupt read failed: 0x%x", d->res); (*d->i)->ClearPipeStallBothEnds(d->i, d->intr); return -1; }
        DBG("interrupt %02x %02x %02x %02x", ev[0], ev[1], ev[2], ev[3]);
        if (!(ev[0] & 0x04)) continue;
        UInt8 poll = 0xa8;
        if ((*d->i)->WritePipeTO(d->i, d->out, &poll, 1, 1000, 2000)) return -1;
        return rd(d, pl, plen);
    }
    return -2;
}
static void drain_lift(fpb_dev *d) { for (int k = 0; k < 3; k++) if (next_event(d, 1.0, NULL, NULL) < 0) break; }

int fpb_open(fpb_dev **out, int verbose) {
    *out = NULL;
    fpb_dev *d = calloc(1, sizeof *d); if (!d) return FPB_FAILED;
    d->seq = 1; d->verbose = verbose;
    io_service_t svc = find_sensor();
    DBG("open: sensor %{public}s", svc ? "found" : "NOT found");
    if (!svc) { free(d); return FPB_NODEV; }
    IOCFPlugInInterface **plug = NULL; SInt32 sc;
    kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &sc);
    IOObjectRelease(svc);
    if (kr || !plug) { free(d); return FPB_NODEV; }
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300), (LPVOID *)&d->i);
    (*plug)->Release(plug);
    if (!d->i) { free(d); return FPB_NODEV; }
    { IOReturn o = (*d->i)->USBInterfaceOpen(d->i);
      if (o) { DBG("open: USBInterfaceOpen failed 0x%x (another process has the sensor?)", o); (*d->i)->Release(d->i); free(d); return FPB_NODEV; } }
    UInt8 ne = 0; (*d->i)->GetNumEndpoints(d->i, &ne);
    for (UInt8 k = 1; k <= ne; k++) {
        UInt8 dir, num, type, ival; UInt16 mps;
        (*d->i)->GetPipeProperties(d->i, k, &dir, &num, &type, &mps, &ival);
        if (type == kUSBBulk && dir == kUSBOut) d->out = k;
        if (type == kUSBBulk && dir == kUSBIn) d->in = k;
        if (type == kUSBInterrupt && dir == kUSBIn) d->intr = k;
    }
    if (!d->out || !d->in || !d->intr || (*d->i)->CreateInterfaceAsyncEventSource(d->i, &d->src) || !d->src) {
        (*d->i)->USBInterfaceClose(d->i); (*d->i)->Release(d->i); free(d); return FPB_PROTO;
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), d->src, RL_MODE);
    int r = cmd(d, CMD_FPS_INIT);
    DBG("open: FPS_INIT reply 0x%02x (0x13 ok, 0x12 already initialized)", r & 0xff);
    if (r != RSP_INIT_OK && r != RSP_INIT_FAIL) { fpb_close(d); return FPB_PROTO; }   // FAIL 103 = already up
    *out = d; return 0;
}

void fpb_cancel(fpb_dev *d) { if (d) d->cancel = 1; }

void fpb_close(fpb_dev *d) {
    if (!d) return;
    cmd(d, CMD_POWER_DOWN);
    if (d->src) { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), d->src, RL_MODE); CFRelease(d->src); }
    (*d->i)->USBInterfaceClose(d->i); (*d->i)->Release(d->i); free(d);
}

int fpb_identify_s(fpb_dev *d, double timeout_s, int tries, fpb_msg_fn msg, void *ctx,
                   char *uid, size_t uid_len, int *score) {
    int rc = FPB_TIMEOUT;
    for (int t = 0; t < tries && rc != FPB_MATCH; t++) {
        if (msg) msg(ctx, t == 0 ? "Touch the fingerprint sensor" : "No match. Try again");
        if (cmd(d, CMD_ID_USER) != RSP_ID_READY) return FPB_PROTO;
        double end = now() + timeout_s; int fin = 0;
        while (!fin && now() < end) {
            UInt8 pl[260]; int n = 0;
            int id = next_event(d, end - now(), pl, &n);
            if (id == -1) return FPB_PROTO;
            if (id == -3) { d->cancel = 0; cmd(d, CMD_CANCEL); next_event(d, 1.0, NULL, NULL); return FPB_CANCELED; }
            if (id == RSP_ID_OK && n >= 3) {
                if (score) *score = pl[0] * 100 + pl[1];
                if (uid && uid_len) { size_t m = (size_t)(n - 3) < uid_len - 1 ? (size_t)(n - 3) : uid_len - 1; memcpy(uid, pl + 3, m); uid[m] = 0; }
                rc = FPB_MATCH; fin = 1;
            } else if (id == RSP_ID_FAIL) {
                int c = errcode(pl, n);
                if (c == ERR_BAD_SCAN) {
                    if (msg) msg(ctx, "Bad scan. Lift and touch again");
                    if (cmd(d, CMD_ID_USER) != RSP_ID_READY) return FPB_PROTO;
                } else if (c == ERR_NO_MATCH) { rc = FPB_NOMATCH; fin = 1; }
                else if (c == ERR_DB_EMPTY || c == ERR_NO_RECORD) { drain_lift(d); return FPB_NOTFOUND; }
                else return FPB_PROTO;
            }
        }
        if (!fin) { cmd(d, CMD_CANCEL); next_event(d, 1.0, NULL, NULL); return FPB_TIMEOUT; }
        drain_lift(d);
    }
    return rc;
}

int fpb_identify(double timeout_s, int tries, fpb_msg_fn msg, void *ctx,
                 char *uid, size_t uid_len, int *score, int verbose) {
    fpb_dev *d; int r = fpb_open(&d, verbose);
    if (r) return r;
    r = fpb_identify_s(d, timeout_s, tries, msg, ctx, uid, uid_len, score);
    fpb_close(d); return r;
}

int fpb_list(fpb_dev *d, fpb_template *out, int max) {
    UInt8 pl[260]; int n = 0, count = 0;
    int id = cmdp(d, CMD_GET_TEMPLATES, NULL, 0, pl, &n);
    for (int guard = 0; guard < 32; guard++) {
        if (id == -1) {                      // reply may come asynchronously
            id = next_event(d, 2.0, pl, &n);
            if (id < 0) return FPB_PROTO;
        }
        if (id == RSP_GENERAL_ERROR) return FPB_UNSUPPORTED;
        if (id == RSP_QUERY_DONE) return count;
        if (id == RSP_QUERY_FAIL) { int c = errcode(pl, n); return (c == ERR_DB_EMPTY || c == ERR_NO_RECORD) ? 0 : FPB_FAILED; }
        if (id != RSP_TEMPLATES || n < 2) return FPB_PROTO;
        int total = pl[0], seqno = pl[1], off = 2;
        while (off < n) {
            int idlen = pl[off++] - 2; if (idlen < 0 || idlen > 100 || off + 2 + idlen > n) break;
            int status = pl[off++], finger = pl[off++];
            if (count < max) { out[count].status = status; out[count].finger = finger;
                memcpy(out[count].uid, pl + off, idlen); out[count].uid[idlen] = 0; }
            count++; off += idlen;
        }
        if (seqno >= total) return count;
        id = cmdp(d, CMD_GET_NEXT_QUERY, NULL, 0, pl, &n);
    }
    return count;
}

int fpb_capacity(fpb_dev *d, int *total, int *empty) {
    UInt8 pl[260]; int n = 0;
    int id = cmdp(d, CMD_DB_CAPACITY, NULL, 0, pl, &n);
    if (id == -1) id = next_event(d, 2.0, pl, &n);
    if (id == RSP_GENERAL_ERROR) return FPB_UNSUPPORTED;
    if (id != RSP_DB_CAPACITY || n < 2) return FPB_PROTO;
    if (total) *total = pl[0]; if (empty) *empty = pl[1];
    return 0;
}

int fpb_enroll(fpb_dev *d, const char *uid, double timeout_s, fpb_msg_fn msg,
               fpb_progress_fn prog, void *ctx) {
    UInt8 p[2 + 100]; int ul = (int)strlen(uid); if (ul > 100) ul = 100;
    p[0] = 0; p[1] = 1; memcpy(p + 2, uid, ul);            // no backup; finger slot 1 (as libfprint)
    if (cmdp(d, CMD_ENROLL, p, ul + 2, NULL, NULL) != RSP_ENROLL_READY) return FPB_PROTO;
    if (msg) msg(ctx, "Touch the sensor, lift, repeat");
    double end = now() + timeout_s;
    while (now() < end) {
        UInt8 pl[260]; int n = 0;
        int id = next_event(d, end - now(), pl, &n);
        if (id == -1) return FPB_PROTO;
        if (id == -2) break;
        if (id == RSP_ENROLL_REPORT && n >= 1) {
            if (prog) prog(ctx, pl[0]);
            end = now() + timeout_s;                           // each touch restarts the timer
        } else if (id == RSP_ENROLL_OK) { if (prog) prog(ctx, 100); drain_lift(d); return FPB_MATCH; }
        else if (id == RSP_ENROLL_FAIL) {
            int c = errcode(pl, n);
            if (msg) { char t[64]; snprintf(t, sizeof t, "Enroll failed (code %d)", c); msg(ctx, t); }
            return c == ERR_DB_FULL ? FPB_FULL : FPB_FAILED;
        }
    }
    cmd(d, CMD_CANCEL); next_event(d, 1.0, NULL, NULL);
    return FPB_TIMEOUT;
}

int fpb_delete(fpb_dev *d, int finger, const char *uid) {
    UInt8 p[1 + 100]; int ul = (int)strlen(uid); if (ul > 100) ul = 100;
    p[0] = (UInt8)finger; memcpy(p + 1, uid, ul);
    UInt8 pl[260]; int n = 0;
    int id = cmdp(d, CMD_DEL_USER, p, ul + 1, pl, &n);
    for (int guard = 0; guard < 50; guard++) {
        if (id == RSP_DEL_OK) return 1;
        if (id == RSP_DEL_FAIL) { int c = errcode(pl, n); return (c == ERR_NO_RECORD || c == ERR_DB_EMPTY) ? FPB_NOTFOUND : FPB_FAILED; }
        if (id != RSP_DEL_PROGRESS && id != -1) return FPB_PROTO;
        id = next_event(d, 5.0, pl, &n);
        if (id < 0) return FPB_PROTO;
    }
    return FPB_PROTO;
}

void fpb_make_uid(char *out, size_t n, int finger, const char *username) {
    time_t t = time(NULL); struct tm tm; localtime_r(&t, &tm);
    snprintf(out, n, "FP1-%04d%02d%02d-%d-%08X-%s", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             finger, arc4random(), username);
    if (strlen(out) > 100) out[100] = 0;
}
