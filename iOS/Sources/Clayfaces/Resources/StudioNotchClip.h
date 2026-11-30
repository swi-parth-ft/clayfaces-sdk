#pragma once

inline bool lumaOutsideStage(float2 position, float4 window, float openingTop, constant float *cornerProfile) {
    if (window.z != 0) {
        float x = abs(position.x * window.x - window.y), y = position.y * window.x - openingTop;
        float h = window.w, w = abs(window.z) * 0.5f;
        if (y < 0 || y > h) return true;
        if (cornerProfile[0] > 0) {
            float t = 128 * sqrt(saturate(min(y, h-y) / cornerProfile[0]));
            uint row = uint(t);
            float inset = mix(cornerProfile[1 + row], cornerProfile[1 + min(row + 1, 128u)], fract(t));
            return x > w - inset;
        }
        float r = min(40.0f, h * 0.5f);
        if (window.z < 0) {
            float shoulder = min(12.0f, h / 3);
            w -= shoulder;
            if (y < shoulder) w += shoulder - sqrt(max(0.0f, 2*shoulder*y-y*y));
            if (y > h-r) w -= r * pow(1 - sqrt(max(0.0f, (h-y)/max(r,0.001f))), 2.0f);
        } else {
            float d = max(r-y, max(0.0f,y-h+r));
            w -= r-sqrt(max(0.0f,r*r-d*d));
        }
        return x > w;
    }
    return false;
}
