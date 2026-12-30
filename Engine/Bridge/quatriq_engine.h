/* SPDX-License-Identifier: AGPL-3.0-only
 * Quatriq's bridge to OrcaSlicer's libslic3r, for the Snapmaker U1: up to four filaments, one per toolhead.
 * A plain C interface, so Swift can call it and none of libslic3r's C++ leaks into the app. */
#ifndef QUATRIQ_ENGINE_H
#define QUATRIQ_ENGINE_H
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const char *name;
    const float *corners;      /* x y z per corner, three corners per triangle, in plate millimeters */
    int64_t triangles;
    int32_t toolhead;          /* 0 to 3 */
    const char *const *paint;  /* one Orca paint code per triangle (NULL where unpainted), or NULL for no paint;
                                  its filament numbers are toolheads, from 1 */
    int32_t object;            /* parts with the same number print as one thing; they count up from 0 */
} quatriq_part;

/* One more of a thing, moved this far from it. */
typedef struct { int32_t object; float x, y; } quatriq_copy;

typedef struct {
    const quatriq_part *parts;
    int32_t part_count;
    const quatriq_copy *copies;
    int32_t copy_count;
    const char *process;              /* Orca's preset name, such as "0.20mm Standard @Snapmaker U1 (0.4 nozzle)" */
    const char *filament[4];          /* Orca's filament preset for each toolhead */
    const char *color[4];             /* "#RRGGBB" for each toolhead */
    const char *const *keys;          /* settings that differ from the preset, in Orca's own words */
    const char *const *values;
    int32_t setting_count;
    const int32_t *filament_heads;    /* the same for the filaments: which toolhead, which setting, what value */
    const char *const *filament_keys;
    const char *const *filament_values;
    int32_t filament_setting_count;
    const char *name;
    const char *output;               /* where the G-code goes */
    int32_t threads;
} quatriq_job;

typedef struct {
    double seconds;
    double grams[4];
    int32_t layers;
    int32_t tool_changes;
    char message[1024];               /* why it failed, or a warning when it worked; empty for neither */
} quatriq_result;

/* Called now and then from any thread, with 0 to 100. Return false to stop. */
typedef bool (*quatriq_progress)(void *context, int32_t percent, const char *what);

typedef enum { QUATRIQ_OK = 0, QUATRIQ_FAILED = 1, QUATRIQ_STOPPED = 2 } quatriq_status;

/* resources: the folder with "profiles" and "info" in it. work: a folder it may write in. Blocks until it's done;
 * one job at a time, others wait. */
__attribute__((visibility("default")))
quatriq_status quatriq_slice(const char *resources, const char *work, const quatriq_job *job, quatriq_progress progress,
                         void *context, quatriq_result *result);

/* What Orca knows about settings, for the screens that change them. kind: 0 print, 1 filament. preset: its name.
 * keys: Orca's setting names, one per line. Gives back a JSON list with each one's name, explanation, unit, limits,
 * choices and its value in that preset, or NULL. Free it with quatriq_free. */
__attribute__((visibility("default"))) char *quatriq_settings(const char *resources, const char *work, int32_t kind, const char *preset, const char *keys);
__attribute__((visibility("default"))) void quatriq_free(char *text);

/* The way up Orca would print a thing: the least support and the best grip on the plate. Writes a rotation, row by row.
 * False when it can't tell. */
__attribute__((visibility("default"))) bool quatriq_orient(const float *corners, int64_t triangles, float rotation[9]);

/* OrcaSlicer's version, such as "2.5.4". */
__attribute__((visibility("default"))) const char *quatriq_engine_version(void);

#ifdef __cplusplus
}
#endif
#endif
