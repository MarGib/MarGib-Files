// The same as page.glsl, for Windows, but without sliding, which needs no shader there. Older cards take no more than 512
// instructions, and this has fewer. Shaders do not take it apart while the program runs: windows/Assets/page.ps is made
// from it with   fxc /T ps_3_0 /E book /O3 /Fo windows/Assets/page.ps shared/reader/page.hlsl
// Lengths are in points of the window. The place (0, 0) is the top of the spine.

float2 room : register(c0);      // size of the whole view
float2 origin : register(c1);    // of the spine, from the top left corner of the view
float2 page : register(c2);      // width and height of one page
float2 normal : register(c3);    // the direction in which the page rolls
float2 roll : register(c4);      // where the cylinder stands, and its radius
float4 about : register(c5);     // one page instead of two; there is a page to the left; width of the pages below, left and right
float4 paper : register(c6);
sampler2D below_left : register(s0);
sampler2D below_right : register(s1);
sampler2D front : register(s2);
sampler2D back : register(s3);

#define stand roll.x
#define radius roll.y
#define is_single (about.x > 0.5)
#define has_left (about.y > 0.5)

float4 sheet(sampler2D from, float2 p) { return float4(tex2Dlod(from, float4(p / page, 0, 0)).rgb, 1); }

bool is_on_page(float2 p) { return p.x >= 0 && p.x <= page.x && p.y >= 0 && p.y <= page.y; }

// Darker towards the spine
float fold(float x)
{
    float dark = exp(-abs(x) / (page.x * 0.045)) * 0.20 + exp(-abs(x) / (page.x * 0.16)) * 0.07;
    return 1 - dark * (is_single ? 0.45 : 1);
}

// What lies, with the edges of the pages below and the shadow on the desk
float4 lying(float2 p)
{
    bool is_left = p.x < 0;
    bool is_high = p.y >= 0 && p.y <= page.y;
    if (is_high && !is_left && p.x <= page.x) return float4(sheet(below_right, p).rgb * fold(p.x), 1);
    if (is_high && is_left && !is_single && has_left && p.x >= -page.x) return float4(sheet(below_left, float2(p.x + page.x, p.y)).rgb * fold(p.x), 1);
    float out_by = is_left ? -page.x - p.x : p.x - page.x;
    float wide = is_left ? about.z : about.w;
    if (out_by > 0 && out_by < wide && p.y >= out_by * 0.35 && p.y <= page.y - out_by * 0.35 && !(is_left && is_single))
        return float4(lerp(paper.rgb, 0.5, 0.40 - 0.20 * step(0.5, frac(out_by * 0.5))), 1);
    float2 low = float2(is_single || !has_left ? 0 : -page.x, 0);
    float2 away = max(max(low - p, p - page), 0);
    away.y = max(away.y - 4, 0);
    return float4(0, 0, 0, 0.17 * exp(-length(away) / 12));
}

float4 rolling(float2 p)
{
    const float PI = 3.14159265;
    float s = dot(p, normal) - stand;
    float4 seen = lying(p);
    if (s > radius)
    {
        // The shadow that the roll throws before itself
        float2 a = p - normal * (s - radius);
        if (a.y > -30 && a.y < page.y + 30 && seen.a > 0.99) seen.rgb *= 1 - 0.34 * exp(-(s - radius) / (radius * 0.8 + 6)) * min(1, radius / 9);
        return seen;
    }
    float angle = s > 0 ? asin(clamp(s / radius, 0, 1)) : 0;
    float2 over = s > 0 ? p + normal * (radius * (PI - angle) - s) : p + normal * (PI * radius - 2 * s);
    if (is_on_page(over) && (!is_single || p.x >= 0))
    {
        if (is_single) seen = float4(lerp(paper.rgb, sheet(front, over).rgb, 0.13), 1);
        else seen = sheet(back, float2(page.x - over.x, over.y));
        float shine = (s - radius * 0.45) / (radius * 0.25 + 0.5);
        seen.rgb *= 0.80 + 0.20 * (s > 0 ? cos(angle) : 1);
        seen.rgb += 0.05 * exp(-shine * shine);
        seen.rgb *= fold(over.x);
        return seen;
    }
    float2 under = s > 0 ? p + normal * (radius * angle - s) : p;
    if (is_on_page(under) && p.x >= 0)
    {
        seen = float4(sheet(front, under).rgb * fold(under.x), 1);
        if (s > 0) seen.rgb *= 0.55 + 0.45 * cos(angle);
    }
    // The shadow of the part that has turned over
    float2 away = max(max(-over, over - page), 0);
    if (seen.a > 0.99) seen.rgb *= 1 - 0.30 * exp(-length(away) / (radius * 0.55 + 5)) * min(1, radius / 9);
    return seen;
}

float4 book(float2 place : TEXCOORD) : COLOR
{
    float2 p = place * room - origin;
    float4 seen = rolling(p);
    return float4(seen.rgb * seen.a, seen.a);
}
