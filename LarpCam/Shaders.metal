#include <metal_stdlib>
using namespace metal;

// Muss zu OverlayUniforms in Viewfinder.swift passen (72 Byte)
struct OverlayUniforms {
    float4 crop;      // x, y, w, h normalisiert, oben links
    float2 subject;
    float2 target;
    float2 size;      // Drawable in Pixeln
    float roll;       // Grad
    float hasPlan;
    float scale;      // Pixel pro Punkt
    float level;      // 1 = Wasserwaage zeigen
    float aligned;    // 1 = Sweet Spot erreicht
    float grid;       // 0 aus, 1 Drittel, 2 Goldener Schnitt, 3 Diagonalen, 4 Kreuz, 5 Quadrat
    float pad;
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut overlayVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float segDist(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    return length(pa - ba * h);
}

static float stroke(float d, float w) {
    return 1.0 - smoothstep(w * 0.5 - 0.75, w * 0.5 + 0.75, d);
}

static float4 over(float4 dst, float3 rgb, float a) {
    float oa = a + dst.a * (1.0 - a);
    float3 c = (rgb * a + dst.rgb * dst.a * (1.0 - a)) / max(oa, 1e-4);
    return float4(c, oa);
}

fragment float4 overlayFragment(VOut in [[stage_in]], constant OverlayUniforms& u [[buffer(0)]]) {
    const float3 ink = float3(0.949, 0.937, 0.918);
    const float3 acc = float3(1.0, 0.839, 0.039);
    float2 px = in.uv * u.size;
    float k = u.scale;
    float4 c = float4(0.0);

    if (u.hasPlan > 0.5) {
        float4 r = u.crop * float4(u.size, u.size);
        bool inside = px.x >= r.x && px.x <= r.x + r.z && px.y >= r.y && px.y <= r.y + r.w;
        if (!inside) c = over(c, float3(0.0), u.aligned > 0.5 ? 0.6 : 0.45);

        // Drittel-Raster
        if (inside) {
            float d = min(min(abs(px.x - (r.x + r.z / 3.0)), abs(px.x - (r.x + r.z * 2.0 / 3.0))),
                          min(abs(px.y - (r.y + r.w / 3.0)), abs(px.y - (r.y + r.w * 2.0 / 3.0))));
            c = over(c, ink, stroke(d, 1.0 * k) * 0.35);
        }

        // Eckwinkel
        float L = min(r.z, r.w) * 0.12;
        float2 tl = r.xy, tr = float2(r.x + r.z, r.y), bl = float2(r.x, r.y + r.w), br = r.xy + r.zw;
        float db = 1e5;
        db = min(db, min(segDist(px, tl, tl + float2(L, 0)), segDist(px, tl, tl + float2(0, L))));
        db = min(db, min(segDist(px, tr, tr - float2(L, 0)), segDist(px, tr, tr + float2(0, L))));
        db = min(db, min(segDist(px, bl, bl + float2(L, 0)), segDist(px, bl, bl - float2(0, L))));
        db = min(db, min(segDist(px, br, br - float2(L, 0)), segDist(px, br, br - float2(0, L))));
        c = over(c, u.aligned > 0.5 ? acc : ink, stroke(db, (u.aligned > 0.5 ? 4.0 : 3.0) * k));

        // Pfeil vom Motiv zum Zielpunkt, verschwindet sobald alles passt
        float2 s = u.subject * u.size, t = u.target * u.size;
        float len = length(t - s);
        bool guiding = u.aligned < 0.5;
        if (guiding && len > 24.0 * k) {
            float2 dir = (t - s) / len, nrm = float2(-dir.y, dir.x);
            float2 a = s + dir * 14.0 * k, e = t - dir * 10.0 * k;
            float da = segDist(px, a, e);
            da = min(da, segDist(px, e, e - dir * 9.0 * k + nrm * 6.0 * k));
            da = min(da, segDist(px, e, e - dir * 9.0 * k - nrm * 6.0 * k));
            c = over(c, ink, stroke(da, 2.0 * k));
        }
        if (guiding && len > 24.0 * k) {
            c = over(c, ink, stroke(abs(length(px - s) - 10.0 * k), 2.0 * k));
            c = over(c, acc, 1.0 - smoothstep(5.0 * k - 0.75, 5.0 * k + 0.75, length(px - t)));
        }
    }

    // Gitter, wenn kein Rahmen geführt wird
    if (u.grid > 0.5 && u.hasPlan < 0.5) {
        float2 S = u.size;
        float d = 1e5;
        int g = int(u.grid + 0.5);
        if (g == 1 || g == 2) {
            float f = g == 1 ? 1.0 / 3.0 : 0.381966;
            d = min(min(abs(px.x - S.x * f), abs(px.x - S.x * (1.0 - f))), min(abs(px.y - S.y * f), abs(px.y - S.y * (1.0 - f))));
        } else if (g == 3) {
            d = min(segDist(px, float2(0.0), S), segDist(px, float2(S.x, 0.0), float2(0.0, S.y)));
            d = min(d, min(abs(px.x - S.x / 3.0), abs(px.x - S.x * 2.0 / 3.0)));
        } else if (g == 4) {
            float2 m = S * 0.5;
            d = min(segDist(px, m - float2(14.0 * k, 0.0), m + float2(14.0 * k, 0.0)),
                    segDist(px, m - float2(0.0, 14.0 * k), m + float2(0.0, 14.0 * k)));
            d = min(d, min(abs(px.x - S.x * 0.5), abs(px.y - S.y * 0.5)) + 2.0 * k * step(18.0 * k, length(px - m)) * 1e4);
        } else if (g == 5) {
            float side = S.x;
            float y0 = (S.y - side) * 0.5;
            d = min(abs(px.y - y0), abs(px.y - (y0 + side)));
            d = min(d, min(abs(px.x - S.x / 3.0), abs(px.x - S.x * 2.0 / 3.0)));
        }
        c = over(c, ink, stroke(d, 1.0 * k) * 0.4);
    }

    // Wasserwaage: bleibt parallel zum echten Horizont, rot wenn gerade
    if (u.level > 0.5) {
        float2 m = u.size * 0.5;
        bool flat = abs(u.roll) < 1.0;
        float a = flat ? 0.0 : -u.roll * M_PI_F / 180.0;
        float2 d = float2(cos(a), sin(a));
        float g = 12.0 * k, w = 48.0 * k;
        float dl = min(segDist(px, m - d * (g + w), m - d * g), segDist(px, m + d * g, m + d * (g + w)));
        c = over(c, flat ? acc : ink, stroke(dl, (flat ? 2.0 : 1.5) * k) * (flat ? 1.0 : 0.8));
    }
    return c;
}
