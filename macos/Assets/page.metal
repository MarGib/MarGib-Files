// Pages of an open book, and one of them being turned. The same as shared/reader/page.glsl, for the graphics of macOS: the page rolls
// over a cylinder, and for each point of the screen this finds what is seen there, the front of the page, its back or what lies below,
// with light and shadow. Lengths are in points of the window. The place (0, 0) is the top of the spine.
#include <metal_stdlib>
using namespace metal;

struct Values {
    float2 origin;      // of the spine, from the top left corner of the window
    float2 page;        // width and height of one page
    float2 normal;      // the direction in which the page rolls, and where the cylinder stands, and its radius
    float2 stack;       // width of the pages below, left and right
    float4 paper;
    float density;      // points of the screen for one of the window
    float stand;
    float radius;
    float turned;       // for sliding, from 0 to 1
    int mode;           // 0 lies, 1 rolls, 2 slides
    int is_single;      // one page instead of two
    int has_left;       // there is a page to the left
};

struct Book {
    constant Values &v;
    texture2d<float> below_left, below_right, front, back;

    float4 sheet(texture2d<float> from, float2 p) const {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        return float4(from.sample(smooth, p / v.page).rgb, 1);
    }
    bool is_on_page(float2 p) const { return p.x >= 0 && p.x <= v.page.x && p.y >= 0 && p.y <= v.page.y; }

    // Darker towards the spine
    float fold(float x) const {
        float dark = exp(-abs(x) / (v.page.x * 0.045)) * 0.20 + exp(-abs(x) / (v.page.x * 0.16)) * 0.07;
        return 1 - dark * (v.is_single ? 0.45 : 1.0);
    }

    // What lies, with the edges of the pages below and the shadow on the desk
    float4 lying(float2 p) const {
        float2 page = v.page;
        if (p.y >= 0 && p.y <= page.y) {
            if (p.x >= 0 && p.x <= page.x) return float4(sheet(below_right, p).rgb * fold(p.x), 1);
            if (!v.is_single && v.has_left && p.x < 0 && p.x >= -page.x) return float4(sheet(below_left, float2(p.x + page.x, p.y)).rgb * fold(p.x), 1);
        }
        float out_by = p.x > page.x ? p.x - page.x : -page.x - p.x;
        float wide = p.x > 0 ? v.stack.y : v.stack.x;
        if (out_by > 0 && out_by < wide && p.y >= out_by * 0.35 && p.y <= page.y - out_by * 0.35 && (p.x > 0 || !v.is_single)) return float4(mix(v.paper.rgb, float3(0.5), 0.40 - 0.20 * step(0.5, fract(out_by * 0.5))), 1);
        float2 low = float2(v.is_single || !v.has_left ? 0.0 : -page.x, 0);
        float2 away = max(max(low - p, p - page), 0.0);
        away.y = max(away.y - 4, 0.0);
        return float4(0, 0, 0, 0.17 * exp(-length(away) / 12));
    }

    float4 sliding(float2 p) const {
        float2 page = v.page;
        float wide = v.is_single ? page.x : 2 * page.x, left = v.is_single ? 0.0 : -page.x;
        if (p.y < 0 || p.y > page.y || p.x < left || p.x > page.x) return lying(p);
        float x = p.x - left + v.turned * wide;
        if (v.is_single) return x < page.x ? sheet(front, float2(x, p.y)) : sheet(below_right, float2(x - page.x, p.y));
        if (x < page.x) return sheet(below_left, float2(x, p.y));
        if (x < 2 * page.x) return sheet(front, float2(x - page.x, p.y));
        if (x < 3 * page.x) return sheet(back, float2(x - 2 * page.x, p.y));
        return sheet(below_right, float2(x - 3 * page.x, p.y));
    }

    float4 rolling(float2 p) const {
        float2 page = v.page;
        float radius = v.radius, s = dot(p, v.normal) - v.stand;
        float4 seen = lying(p);
        if (s > radius) {
            // The shadow that the roll throws before itself
            float2 a = p - v.normal * (s - radius);
            if (a.y > -30 && a.y < page.y + 30 && seen.a > 0.99) seen.rgb *= 1 - 0.34 * exp(-(s - radius) / (radius * 0.8 + 6)) * min(1.0, radius / 9);
            return seen;
        }
        float angle = s > 0 ? asin(clamp(s / radius, 0.0, 1.0)) : 0.0;
        float2 over = s > 0 ? p + v.normal * (radius * (M_PI_F - angle) - s) : p + v.normal * (M_PI_F * radius - 2 * s);
        if (is_on_page(over) && (!v.is_single || p.x >= 0)) {
            seen = v.is_single ? float4(mix(v.paper.rgb, sheet(front, over).rgb, 0.13), 1) : sheet(back, float2(page.x - over.x, over.y));
            seen.rgb *= 0.80 + 0.20 * (s > 0 ? cos(angle) : 1.0);
            float light = (s - radius * 0.45) / (radius * 0.25 + 0.5);
            seen.rgb += 0.05 * exp(-light * light);
            seen.rgb *= fold(over.x);
            return seen;
        }
        float2 under = s > 0 ? p + v.normal * (radius * angle - s) : p;
        if (is_on_page(under) && p.x >= 0) {
            seen = float4(sheet(front, under).rgb * fold(under.x), 1);
            if (s > 0) seen.rgb *= 0.55 + 0.45 * cos(angle);
        }
        // The shadow of the part that has turned over
        float2 away = max(max(-over, over - page), 0.0);
        if (seen.a > 0.99) seen.rgb *= 1 - 0.30 * exp(-length(away) / (radius * 0.55 + 5)) * min(1.0, radius / 9);
        return seen;
    }
};

vertex float4 everything(uint n [[vertex_id]]) { return float4(n == 1 ? 3 : -1, n == 2 ? 3 : -1, 0, 1); }

fragment float4 book(float4 point [[position]], constant Values &v [[buffer(0)]], texture2d<float> below_left [[texture(0)]],
                     texture2d<float> below_right [[texture(1)]], texture2d<float> front [[texture(2)]], texture2d<float> back [[texture(3)]]) {
    Book own = { v, below_left, below_right, front, back };
    float2 p = point.xy / v.density - v.origin;
    float4 seen = v.mode == 1 ? own.rolling(p) : v.mode == 2 ? own.sliding(p) : own.lying(p);
    return float4(saturate(seen.rgb) * seen.a, seen.a);
}
