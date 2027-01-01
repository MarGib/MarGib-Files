// Pages of an open book, and one of them being turned. The page rolls over a cylinder: for each point of the screen this
// finds what is seen there, the front of the page, its back or what lies below, with light and shadow.
// Lengths are in points of the window. The place (0, 0) is the top of the spine.

uniform vec2 origin;       // of the spine, from the top left corner of the window
uniform float height;      // of the window in points of the screen
uniform float density;     // points of the screen for one of the window
uniform vec2 page;         // width and height of one page
uniform vec2 normal;       // the direction in which the page rolls, and where the cylinder stands, and its radius
uniform float stand;
uniform float radius;
uniform float turned;      // for sliding, from 0 to 1
uniform int mode;          // 0 lies, 1 rolls, 2 slides
uniform bool is_single;    // one page instead of two
uniform bool has_left;     // there is a page to the left
uniform vec2 stack;        // width of the pages below, left and right
uniform vec3 paper;
uniform sampler2D below_left;
uniform sampler2D below_right;
uniform sampler2D front;
uniform sampler2D back;

// The points come as blue, green, red
vec4 sheet(sampler2D from, vec2 p) { return vec4(texture(from, p / page).bgr, 1.0); }

bool is_on_page(vec2 p) { return p.x >= 0.0 && p.x <= page.x && p.y >= 0.0 && p.y <= page.y; }

// Darker towards the spine
float fold(float x) {
    float dark = exp(-abs(x) / (page.x * 0.045)) * 0.20 + exp(-abs(x) / (page.x * 0.16)) * 0.07;
    return 1.0 - dark * (is_single ? 0.45 : 1.0);
}

// What lies, with the edges of the pages below and the shadow on the desk
vec4 lying(vec2 p) {
    if (p.y >= 0.0 && p.y <= page.y) {
        if (p.x >= 0.0 && p.x <= page.x) return vec4(sheet(below_right, p).rgb * fold(p.x), 1.0);
        if (!is_single && has_left && p.x < 0.0 && p.x >= -page.x) return vec4(sheet(below_left, vec2(p.x + page.x, p.y)).rgb * fold(p.x), 1.0);
    }
    float out_by = p.x > page.x ? p.x - page.x : -page.x - p.x;
    float wide = p.x > 0.0 ? stack.y : stack.x;
    if (out_by > 0.0 && out_by < wide && p.y >= out_by * 0.35 && p.y <= page.y - out_by * 0.35 && (p.x > 0.0 || !is_single)) return vec4(mix(paper, vec3(0.5), 0.40 - 0.20 * step(0.5, fract(out_by * 0.5))), 1.0);
    vec2 low = vec2(is_single || !has_left ? 0.0 : -page.x, 0.0);
    vec2 away = max(max(low - p, p - page), 0.0);
    away.y = max(away.y - 4.0, 0.0);
    return vec4(0.0, 0.0, 0.0, 0.17 * exp(-length(away) / 12.0));
}

vec4 sliding(vec2 p) {
    float wide = is_single ? page.x : 2.0 * page.x;
    float left = is_single ? 0.0 : -page.x;
    if (p.y < 0.0 || p.y > page.y || p.x < left || p.x > page.x) return lying(p);
    float x = p.x - left + turned * wide;
    if (is_single) return x < page.x ? sheet(front, vec2(x, p.y)) : sheet(below_right, vec2(x - page.x, p.y));
    if (x < page.x) return sheet(below_left, vec2(x, p.y));
    if (x < 2.0 * page.x) return sheet(front, vec2(x - page.x, p.y));
    if (x < 3.0 * page.x) return sheet(back, vec2(x - 2.0 * page.x, p.y));
    return sheet(below_right, vec2(x - 3.0 * page.x, p.y));
}

vec4 rolling(vec2 p) {
    const float PI = 3.14159265;
    float s = dot(p, normal) - stand;
    vec4 seen = lying(p);
    if (s > radius) {
        // The shadow that the roll throws before itself
        vec2 a = p - normal * (s - radius);
        if (a.y > -30.0 && a.y < page.y + 30.0 && seen.a > 0.99) seen.rgb *= 1.0 - 0.34 * exp(-(s - radius) / (radius * 0.8 + 6.0)) * min(1.0, radius / 9.0);
        return seen;
    }
    float angle = s > 0.0 ? asin(clamp(s / radius, 0.0, 1.0)) : 0.0;
    vec2 over = s > 0.0 ? p + normal * (radius * (PI - angle) - s) : p + normal * (PI * radius - 2.0 * s);
    if (is_on_page(over) && (!is_single || p.x >= 0.0)) {
        seen = is_single ? vec4(mix(paper, sheet(front, over).rgb, 0.13), 1.0) : sheet(back, vec2(page.x - over.x, over.y));
        seen.rgb *= 0.80 + 0.20 * (s > 0.0 ? cos(angle) : 1.0);
        seen.rgb += 0.05 * exp(-pow((s - radius * 0.45) / (radius * 0.25 + 0.5), 2.0));
        seen.rgb *= fold(over.x);
        return seen;
    }
    vec2 under = s > 0.0 ? p + normal * (radius * angle - s) : p;
    if (is_on_page(under) && p.x >= 0.0) {
        seen = vec4(sheet(front, under).rgb * fold(under.x), 1.0);
        if (s > 0.0) seen.rgb *= 0.55 + 0.45 * cos(angle);
    }
    // The shadow of the part that has turned over
    vec2 away = max(max(-over, over - page), 0.0);
    if (seen.a > 0.99) seen.rgb *= 1.0 - 0.30 * exp(-length(away) / (radius * 0.55 + 5.0)) * min(1.0, radius / 9.0);
    return seen;
}

vec4 book(vec2 point) {
    vec2 p = vec2(point.x, height - point.y) / density - origin;
    vec4 seen = mode == 1 ? rolling(p) : mode == 2 ? sliding(p) : lying(p);
    return vec4(seen.rgb * seen.a, seen.a);
}
