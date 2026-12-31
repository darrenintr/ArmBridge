#include <metal_stdlib>
using namespace metal;

kernel void transform(const device uint *input [[buffer(0)]],
                      device uint *output [[buffer(1)]]) {
    for (uint index = 0; index < 32; ++index)
        output[index] = input[index] * 9u + 17u;
}

vertex float4 fullscreen(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[] = {{-1, -1}, {3, -1}, {-1, 3}};
    return float4(positions[vertexID], 0, 1);
}

fragment float4 color() {
    return float4(1, 0, 1, 1);
}
