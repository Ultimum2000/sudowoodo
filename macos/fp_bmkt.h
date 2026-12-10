// fp_bmkt.h - minimal userspace driver for the Synaptics FS7606 (USB 06cb:00e9) on macOS.
// Speaks plaintext BMKT as libfprint's synaptics driver does (reimplemented from its source).
#pragma once
#include <stddef.h>

enum { FPB_MATCH = 1, FPB_NOMATCH = 0, FPB_TIMEOUT = -1, FPB_NODEV = -2, FPB_PROTO = -3,
       FPB_FAILED = -4, FPB_FULL = -5, FPB_NOTFOUND = -6, FPB_UNSUPPORTED = -7, FPB_CANCELED = -8 };

typedef void (*fpb_msg_fn)(void *ctx, const char *text);          // user-facing prompts
typedef void (*fpb_progress_fn)(void *ctx, int percent);         // enroll progress 0..100

typedef struct fpb_dev fpb_dev;
typedef struct { int finger; int status; char uid[104]; } fpb_template;

// One-shot identify used by the PAM module (opens, identifies, powers down, closes).
int fpb_identify(double timeout_s, int tries, fpb_msg_fn msg, void *ctx,
                 char *uid, size_t uid_len, int *score, int verbose);

// Session API for the app/CLI.
int  fpb_open(fpb_dev **out, int verbose);                       // FPB_* code; 0 = ok
void fpb_close(fpb_dev *d);                                      // powers down + closes
// Thread-safe: makes a running fpb_identify_s on another thread return FPB_CANCELED within ~0.2 s.
void fpb_cancel(fpb_dev *d);
int  fpb_identify_s(fpb_dev *d, double timeout_s, int tries, fpb_msg_fn msg, void *ctx,
                    char *uid, size_t uid_len, int *score);
// Lists templates on the chip. Returns count (>=0) or FPB_* error.
// NOTE: the FS7606 firmware answers 0x71 with "unknown command" (FPB_UNSUPPORTED), so callers keep
// their own list of enrolled ids (as fprintd does) - see the registry in the CLI/app.
int  fpb_list(fpb_dev *d, fpb_template *out, int max);
// Enrolls a new print under uid (<=100 chars). Returns FPB_MATCH(=1) on success.
int  fpb_enroll(fpb_dev *d, const char *uid, double timeout_s, fpb_msg_fn msg,
                fpb_progress_fn prog, void *ctx);
// Deletes one print (finger slot as reported by list/identify, uid). 1 = deleted.
int  fpb_delete(fpb_dev *d, int finger, const char *uid);
// Template storage: total slots and empty slots (0x74). FPB_UNSUPPORTED if the firmware lacks it.
int  fpb_capacity(fpb_dev *d, int *total, int *empty);
// Builds a libfprint-style user id: FP1-YYYYMMDD-<finger 1..10>-<8 hex>-<username>.
void fpb_make_uid(char *out, size_t n, int finger, const char *username);
