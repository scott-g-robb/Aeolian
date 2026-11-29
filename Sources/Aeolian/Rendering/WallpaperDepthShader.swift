let wallpaperDepthShader = """
  static bool coversDesktopPoint(float2 point, constant float4 *windows, uint count) {
      for (uint i = 0; i < count; ++i) {
          float4 rect = windows[i];
          if (any(point < rect.xy) || any(point > rect.zw)) continue;
          float2 halfSize = (rect.zw - rect.xy) * 0.5;
          float corner = min(18.0, min(halfSize.x, halfSize.y));
          float2 q = abs(point - (rect.xy + halfSize)) - halfSize + corner;
          if (length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) <= corner) return true;
      }
      return false;
  }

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
