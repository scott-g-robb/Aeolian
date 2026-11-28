let wallpaperDepthShader = """
  static float wallpaperVisibility(texture2d<float> depth, float2 world, float2 size,
                                   float4 mapping, float particle, float feather) {
      if (particle >= 0.98) return 1.0;
      float2 screen = world / max(size, float2(1.0));
      float2 uv = float2(screen.x, 1.0 - screen.y) * mapping.xy + mapping.zw;
      if (any(uv < 0.0) || any(uv > 1.0)) return 1.0;
      constexpr sampler linearDepth(coord::normalized, address::clamp_to_edge, filter::linear);
      float wall = depth.sample(linearDepth, uv).r;
      return 1.0 - smoothstep(particle - feather, particle + feather, wall);
  }

  static float3 depthLight(float3 light, float depth) {
      return mix(light * float3(0.91, 0.96, 1.02), light, depth);
  }
"""
