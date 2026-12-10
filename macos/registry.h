// registry.h - host-side list of print ids enrolled on the sensor (the FS7606 can't list its own).
// File: ~/Library/Application Support/SudoWoodo/prints.txt, one id per line. Shared with the app.
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static void reg_path(char *out, size_t n) {
    const char *h = getenv("HOME"); if (!h) h = "/tmp";
    snprintf(out, n, "%s/Library/Application Support/SudoWoodo", h); mkdir(out, 0755);
    strncat(out, "/prints.txt", n - strlen(out) - 1);
}
// Loads ids into ids[max][128]; seeds from the sudo allowed file on first use. Returns count.
static int reg_load(char ids[][128], int max, const char *user) {
    char p[1024]; reg_path(p, sizeof p); int n = 0; char line[512];
    FILE *f = fopen(p, "r");
    if (!f) {                                               // first run: seed from the allowed list
        FILE *a = fopen("/usr/local/etc/sudowoodo/allowed", "r"), *w = fopen(p, "w");
        if (a && w) while (fgets(line, sizeof line, a)) {
            char u[128], id[128]; char *h = strchr(line, '#'); if (h) *h = 0;
            if (sscanf(line, "%127s %127s", u, id) == 2 && !strcmp(u, user)) fprintf(w, "%s\n", id);
        }
        if (a) fclose(a); if (w) fclose(w);
        f = fopen(p, "r"); if (!f) return 0;
    }
    while (n < max && fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0; if (!*line || *line == '#') continue;
        strncpy(ids[n], line, 127); ids[n][127] = 0; n++;
    }
    fclose(f); return n;
}
static void reg_save(char ids[][128], int n) {
    char p[1024]; reg_path(p, sizeof p); FILE *f = fopen(p, "w"); if (!f) return;
    for (int k = 0; k < n; k++) fprintf(f, "%s\n", ids[k]); fclose(f);
}
static void reg_add(const char *id, const char *user) {
    char ids[64][128]; int n = reg_load(ids, 64, user);
    for (int k = 0; k < n; k++) if (!strcmp(ids[k], id)) return;
    if (n < 64) { strncpy(ids[n], id, 127); ids[n][127] = 0; n++; } reg_save(ids, n);
}
static void reg_remove(const char *id, const char *user) {
    char ids[64][128]; int n = reg_load(ids, 64, user), m = 0;
    for (int k = 0; k < n; k++) if (strcmp(ids[k], id)) { if (m != k) memcpy(ids[m], ids[k], 128); m++; }
    reg_save(ids, m);
}
