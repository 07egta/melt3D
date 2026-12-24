// The scene as the Rust engine (engine/src/abi.rs) reads it, and what it gives back.
// Everything is in millimetres; the two files must list the same fields in the same order.
#ifndef MELT_ENGINE_H
#define MELT_ENGINE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// Where a list lies in `MeltScene.numbers`: `first` is a float index, `count` counts items.
typedef struct { uint32_t first, count; } MeltList;

typedef struct {
    uint32_t kind, op;
    /// Which shape of the document this is, -1 for a linked copy.
    int32_t owner;
    uint32_t chamfer;
    /// local = inv * (p - pos) * inv_scale, distance = local distance * min_scale
    float inv[9], pos[3], inv_scale[3], min_scale;
    float size[3], round, params[4], half[3], base_half[3], shell;
    float orient, limit;
    /// How far it melts.
    float blend;
    /// A sphere that holds it: centre, radius.
    float bound[4];
    /// Axis (-1 = none), begin, end, lower, upper, degrees.
    int32_t twist_axis; float twist[5];
    /// Mode (-1 = none), waves, detail, keeps the outline; height, spacing, direction, fade.
    int32_t ripple_mode; float ripple_count; uint32_t ripple_detail, ripple_keep; float ripple[4];
    /// Axis (-1 = none); side, amount, reach.
    int32_t face_axis; float face[3];
    float color[3], color2[3], rough, metal;
    /// Axis (-1 = none), along the shape's own axis, flipped; from, to, soft, strength, half size.
    int32_t grad_axis; uint32_t grad_local, grad_flip; float grad[5];
    MeltList outline, outline2, path, spheres, blends;
    float curve_kmax, curve_closed;
} MeltShape;

typedef struct { float m[9], t[3], s; } MeltInst;

typedef struct {
    uint32_t first, count;            // its shapes
    uint32_t inst_first, inst_count;  // its copies, none = once as it is
    uint32_t op; float blend; int32_t depth; uint32_t linked, direct;
} MeltGroup;

/// Around a twisted shape the distance may be too long by this much: centre, radius, slope per mm.
typedef struct { float c[3], radius, rate; } MeltZone;

typedef struct {
    const MeltShape *shapes; size_t shape_count;
    const MeltGroup *groups; size_t group_count;
    const MeltInst *insts; size_t inst_count;
    const MeltZone *zones; size_t zone_count;
    const float *numbers; size_t number_count;
    uint32_t mode; float drip, ripple;
} MeltScene;

typedef struct {
    double lo[3], hi[3], cell;
    uint32_t threads;
    /// 1, or less to look closer where the distance is only a guess.
    float caution;
    /// Fill `MeltVertex` lists for a picture (edges sharper than 35 degrees split).
    bool picture;
    /// Colours per vertex (without `picture`).
    bool colors;
    /// How far the "how open does it lie" probe reaches.
    float reach;
} MeltOptions;

/// xyz + owner, normal + roughness, colour + metal, smooth normal + openness.
typedef struct { float p[4], n[4], c[4], e[4]; } MeltVertex;

typedef struct {
    size_t vertices, triangles, blocks, cells, sharp;
    /// Every edge has its neighbour.
    bool closed;
    float lo[3], hi[3];
} MeltInfo;

typedef struct MeltJob MeltJob;
typedef bool (*MeltCancel)(void *);

/// Status: 0 done, 1 cancelled, 2 nothing there, 3 too big or too fine.
MeltJob *melt_mesh(const MeltScene *scene, const MeltOptions *options, MeltCancel cancel, void *context, int32_t *status);
MeltInfo melt_info(const MeltJob *job);
/// Copies a picture: `vertices` MeltVertex and `triangles * 3` indices.
void melt_take_picture(const MeltJob *job, MeltVertex *vertices, uint32_t *indices);
/// Copies a plain mesh; any of the three may be null. Positions are xyz_ doubles, triangles abc_, colours rgb_.
void melt_take_mesh(const MeltJob *job, double *positions, uint32_t *triangles, float *colors);
void melt_free(MeltJob *job);

/// Measures `count` points (xyz): 8 floats each: distance, colour, roughness, metal, owner, 0.
void melt_sample(const MeltScene *scene, const float *points, size_t count, float *out);
/// 1 for this layout.
uint32_t melt_version(void);
#endif
