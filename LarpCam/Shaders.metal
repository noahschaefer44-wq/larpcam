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
        if (!inside) c = over(c, float3(0.0), u.aligned > 0.5 ? 0.35 : 0.2);

        // Rahmen: abgerundet, durchgehend gelb
        float rad = 12.0 * k;
        float2 cc = r.xy + r.zw * 0.5;
        float2 q = abs(px - cc) - (r.zw * 0.5 - rad);
        float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rad;
        c = over(c, acc, stroke(abs(sd), (u.aligned > 0.5 ? 4.5 : 3.5) * k));

        // gestrichelte Linie vom Motiv zum Ziel, kleines Kreuz am Ziel
        float2 s = u.subject * u.size, t = u.target * u.size;
        float len = length(t - s);
        if (u.aligned < 0.5 && len > 20.0 * k) {
            float2 dir = (t - s) / len;
            float along = dot(px - s, dir);
            float dash = step(0.5, fract(along / (12.0 * k)));
            float dd = segDist(px, s, t);
            c = over(c, acc, stroke(dd, 3.0 * k) * dash);
            float cr = min(segDist(px, t - float2(7.0 * k, 0), t + float2(7.0 * k, 0)), segDist(px, t - float2(0, 7.0 * k), t + float2(0, 7.0 * k)));
            c = over(c, acc, stroke(cr, 2.0 * k));
        }
    }

    // Gitter, wenn kein Rahmen geführt wird
    if (u.grid > 0.5) {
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

    // Wasserwaage: lange Linie mit Lücke, gelb wenn gerade, grünes Kreuz in der Mitte
    if (u.level > 0.5) {
        const float3 green = float3(0.2, 0.84, 0.36);
        float2 m = u.size * 0.5;
        bool flat = abs(u.roll) < 1.0;
        float a = flat ? 0.0 : -u.roll * M_PI_F / 180.0;
        float2 d = float2(cos(a), sin(a));
        float g = 6.0 * k, w = u.size.x * 0.2;
        float dl = min(segDist(px, m - d * (g + w), m - d * g), segDist(px, m + d * g, m + d * (g + w)));
        c = over(c, flat ? acc : ink, stroke(dl, 2.0 * k) * (flat ? 1.0 : 0.85));
        float cr = min(segDist(px, m - float2(8.0 * k, 0), m + float2(8.0 * k, 0)), segDist(px, m - float2(0, 8.0 * k), m + float2(0, 8.0 * k)));
        c = over(c, green, stroke(cr, 2.0 * k));
    }
    return c;
}
