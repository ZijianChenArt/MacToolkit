// Adapted from fx-xf/duo and DuoLikeAnimation. See Resources/Duo-LICENSE.txt.
/// Metal Shading Language source, compiled on demand with
/// `MTLDevice.makeLibrary(source:options:)` so the app builds without the
/// offline Metal toolchain.
///
/// The desktop is treated as a flat panel hinged along the bottom edge of the
/// screen, tilting away from a viewer who stays put — so it settles downward as
/// the lid comes down. Frosting and dimming grow continuously with
/// the gap between the panel and the screen, after the frosted-glass model of
/// elijah-semyonov/DuoLikeAnimation (MIT).
enum DuoShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 size;        // desktop and screen, in pixels
        float eye;          // eye to the screen plane, pixels
        float tilt;         // radians the panel has tilted away from the viewer
        float blurSpread;   // blur radius per pixel of panel-to-screen gap
        float darkening;    // light lost per pixel of blur radius
        float corner;       // radius of the panel's rounded top corners, pixels
        float maxLod;
    };

    struct VOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VOut foldVertex(uint vid [[vertex_id]])
    {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    struct Projection { float2 panel; float gap; };

    static Projection project(float2 coord, constant Uniforms &U)
    {
        // Measure upward from the hinge. At steep tilts some eye rays miss
        // the panel entirely; keep a finite, defocused continuation there.
        float st = sin(U.tilt);
        float ct = cos(U.tilt);
        float height = (1.0 - coord.y) * U.size.y;
        float slope = ct + st * (0.5 * U.size.y - height) / U.eye;
        float y = height / max(slope, 0.08);
        float gap = y * st;
        float x = (coord.x - 0.5) * U.size.x * (1.0 + gap / U.eye) + 0.5 * U.size.x;
        return { float2(x, y), gap };
    }

    // The projected outline is a light falloff, never a clip rectangle.
    // Spread it on both sides, independently of the user's blur slider.
    static float transmission(Projection hit, constant Uniforms &U)
    {
        float2 inside = float2(0.5 * U.size.x - abs(hit.panel.x - 0.5 * U.size.x),
                               U.size.y - hit.panel.y);
        float spread = max(U.size.y * 0.028, 2.0 * U.corner) + hit.gap * (0.29 + U.blurSpread);
        float2 light = 1.0 / (1.0 + exp2(-4.5 * inside / spread));
        float rim = smoothstep(0.0, 0.22, hit.gap / U.size.y);
        float density = hit.gap * (0.035 + 0.72 * U.blurSpread) * U.darkening;
        // Scattered light carries a little of the local color past the
        // projected edge. A quadratic tail keeps soft darks at half travel.
        float throughput = mix(1.0, 0.15 + 0.85 * light.x * light.y, rim);
        float falloff = 1.0 + 0.54 * density;
        return throughput / (falloff * falloff);
    }

    static float3 frost(texture2d<float> desktop, float2 uv, float radius, constant Uniforms &U)
    {
        // Extend edge colors into the scattering kernel. Sampling transparent
        // black or discarding outlying taps would bring the hard rim back.
        constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float footprint = max(length(dfdx(uv) * U.size), length(dfdy(uv) * U.size));
        float lod = clamp(log2(max(footprint, radius * 0.56)), 0.0, U.maxLod);
        float3 center = desktop.sample(smp, uv, level(lod)).rgb;
        if (radius < 0.25) return center;

        // Two interleaved hexagons. Fixed, symmetric weights keep the grain
        // and brightness stable as fractional mip levels change with tilt.
        constexpr float2 inner[] = { float2(1, 0), float2(0.5, 0.8660254), float2(-0.5, 0.8660254) };
        float2 step = radius / U.size;
        float3 color = center * 0.16;
        for (int i = 0; i < 3; ++i) {
            float2 a = inner[i] * 0.42 * step;
            float2 b = float2(-inner[i].y, inner[i].x) * 0.90 * step;
            color += 0.09 * (desktop.sample(smp, uv + a, level(lod)).rgb +
                             desktop.sample(smp, uv - a, level(lod)).rgb);
            color += 0.05 * (desktop.sample(smp, uv + b, level(lod)).rgb +
                             desktop.sample(smp, uv - b, level(lod)).rgb);
        }
        return mix(center, color, smoothstep(0.25, 1.0, radius));
    }

    fragment float4 foldFragment(VOut in [[stage_in]],
                                 texture2d<float> desktop [[texture(0)]],
                                 constant Uniforms &U [[buffer(0)]])
    {
        Projection hit = project(in.uv, U);
        float radius = U.blurSpread * (1.25 * hit.gap + 0.035 * U.size.y * sin(U.tilt));
        float relative = radius / (U.size.y * 0.135);
        radius *= rsqrt(1.0 + relative * relative);
        float2 uv = float2(hit.panel.x, U.size.y - hit.panel.y) / U.size;
        // Ease the sampling footprint inward near a boundary. Even when
        // the central ray misses, a band of nearby colors contributes.
        float2 overhang = max(-uv, uv - 1.0) * U.size;
        float diffusion = max(0.0, max(overhang.x, overhang.y));
        radius += 0.075 * U.size.y * smoothstep(0.0, 0.28 * U.size.y, diffusion);
        uv = clamp(uv, -0.3 * radius / U.size, 1.0 + 0.3 * radius / U.size);
        float3 color = frost(desktop, uv, radius, U);
        return float4(color * transmission(hit, U), 1.0);
    }

    // Only shade the native, live lock-screen blur. Leave the clock and
    // sign-in regions clear with the same mask as DuoLockFrost.
    fragment float4 lockFragment(VOut in [[stage_in]], constant Uniforms &U [[buffer(0)]])
    {
        float2 uv = in.uv;
        float alpha = 0.91 * (1.0 - transmission(project(uv, U), U));
        float sides = smoothstep(0.14, 0.34, abs(uv.x - 0.5));
        float middle = smoothstep(0.29, 0.49, uv.y) * (1.0 - smoothstep(0.53, 0.70, uv.y));
        return float4(0.0, 0.0, 0.0, alpha * mix(sides, 1.0, middle));
    }
    """
}
