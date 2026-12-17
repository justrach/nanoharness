#include <metal_stdlib>
using namespace metal;

// A single ink ring in the mic overlay's 60 × 60 point bounds.
[[ stitchable ]] half4 codeGraffKeyboardLight(
    float2 position, half4 color, float progress
) {
    float t = saturate(progress);
    float radius = mix(17.0f, 29.0f, t);
    float distanceToRing = abs(length(position - float2(30.0f, 30.0f)) - radius);
    float coverage = 1.0f - smoothstep(0.25f, 0.75f, distanceToRing);
    float fade = smoothstep(0.0f, 0.25f, t) * (1.0f - smoothstep(0.25f, 1.0f, t));

    // SwiftUI supplies premultiplied color; mask RGB and alpha together.
    return color * half(0.42f * coverage * fade);
}
