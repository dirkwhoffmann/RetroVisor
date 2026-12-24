// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

#include <metal_stdlib>
#include "ColorToolbox.metal"
#include "MathToolbox.metal"

using namespace metal;

namespace sankara {

    struct Uniforms {

        // General
        uint  PAL;
        float GAMMA_INPUT;
        float GAMMA_OUTPUT;
        float BRIGHT_BOOST;
        float TEX_SCALE;
        uint  RESAMPLE_FILTER;
        uint  BLUR_FILTER;
        
        // Composite video effects
        uint  CV_ENABLE;
        float CV_CONTRAST;
        float CV_BRIGHTNESS;
        float CV_SATURATION;
        float CV_TINT;
        float CV_CHROMA_BOOST;
        float CV_CHROMA_BLUR;

        // Scanlines
        uint  SCANLINES_ENABLE;
        uint  SCANLINE_DISTANCE;
        float SCANLINE_BLUR;
        float SCANLINE_BLOOM;
        float SCANLINE_GAIN;
        float SCANLINE_LOSS;
        float SCANLINE_WEIGHT[8];

        // Bloom effect
        uint  BLOOM_ENABLE;
        float BLOOM_THRESHOLD;
        float BLOOM_INTENSITY;
        float BLOOM_RADIUS_X;
        float BLOOM_RADIUS_Y;

        // Dot mask
        uint  DOTMASK_ENABLE;
        uint  DOTMASK_TYPE;
        uint  DOTMASK_COLOR;
        uint  DOTMASK_SIZE;
        float DOTMASK_SATURATION;
        float DOTMASK_BRIGHTNESS;
        float DOTMASK_BLUR;
        float DOTMASK_GAIN;
        float DOTMASK_LOSS;
        
        // Debugging
        uint  DEBUG_ENABLE;
        uint  DEBUG_TEXTURE;
        float DEBUG_MIPMAP;
    };
    
    //
    // Utilities
    //

    inline Color3 sampleRGB(texture2d<half> tex, sampler sam, float2 uv, float mipLevel = 0) {
        
        return tex.sample(sam, uv, level(mipLevel)).rgb;
    }

    inline Color3 sampleYCC(texture2d<half> tex, sampler sam, float2 uv, float mipLevel = 0) {

        float2 clampedUV = clamp(uv, float2(0.01, 0.01), float2(0.99, 0.99));
        return tex.sample(sam, clampedUV, level(mipLevel)).rgb + Color3(0.0, -0.5, -0.5);
    }
    
    //
    // Split kernel (RGB to YUV or YIQ)
    //
    
    kernel void split(texture2d<half, access::sample> src [[ texture(0) ]], // RGB
                      texture2d<half, access::write>  ycc [[ texture(1) ]], // Luma / Chroma
                      texture2d<half, access::write>  yc0 [[ texture(2) ]], // Luma
                      texture2d<half, access::write>  yc1 [[ texture(3) ]], // First Chroma
                      texture2d<half, access::write>  yc2 [[ texture(4) ]], // Second Chroma
                      texture2d<half, access::write>  bri [[ texture(5) ]], // Brightness texture
                      constant Uniforms               &u  [[ buffer(0)  ]],
                      sampler                         sam [[ sampler(0) ]],
                      uint2                           gid [[ thread_position_in_grid ]])
    {
        // Normalize gid to [0..1]
        Coord2 uv = (Coord2(gid) + 0.5) / Coord2(ycc.get_width(), ycc.get_height());

        // Read pixel
        Color3 rgb = sampleRGB(src, sam, uv);

        // Apply gamma correction
        rgb = pow(rgb, Color3(u.GAMMA_INPUT));
        
        // Split components
        Color3 split = RGB2YCC(rgb, u.PAL);
        
        if (u.BLOOM_ENABLE || u.DEBUG_ENABLE) {
            
            // Create the filter math
            float mask = smoothstep(u.BLOOM_THRESHOLD, 1.0, float(split.x));

            // Scale the bright part
            bri.write(split.x * mask * 2.0 * u.BLOOM_INTENSITY, gid);
        }
        
        if (u.CV_ENABLE || u.DEBUG_ENABLE) {
            
            // Prepare the input textures for the composite filter and the debugger
            yc0.write(split.x, gid);
            yc1.write(split.y + 0.5, gid);
            yc2.write(split.z + 0.5, gid);
        }

        if (!u.CV_ENABLE) {
            
            // Assemble the final ycc texture, so we can bypass the composite filter
            ycc.write(Color4(split.x, split.y + 0.5, split.z + 0.5, 1.0), gid);
        }
    }

    //
    // Composite effect kernel
    //
    
    kernel void composite(texture2d<half, access::sample> ch0 [[ texture(0) ]], // Luma
                          texture2d<half, access::sample> ch1 [[ texture(1) ]], // Chroma
                          texture2d<half, access::sample> ch2 [[ texture(2) ]], // Chroma
                          texture2d<half, access::write>  ycc [[ texture(3) ]],
                          constant Uniforms               &u  [[ buffer(0)  ]],
                          sampler                         sam [[ sampler(0) ]],
                          uint2                           gid [[ thread_position_in_grid ]])
    {
        Color y  = ch0.read(gid).x;
        Color c1 = ch1.read(gid).x - 0.5;
        Color c2 = ch2.read(gid).x - 0.5;
        
        // Adjust contrast and brightness (uniforms in [0..1])
        y = ((y - 0.5) * u.CV_CONTRAST + 0.5) + u.CV_BRIGHTNESS;

        // Adjust saturation and tint (uniforms in [0..1])
        float cosA = cos(u.CV_TINT), sinA = sin(u.CV_TINT);
        float2 cc = float2(c1 * cosA - c2 * sinA, c1 * sinA + c2 * cosA) * u.CV_SATURATION;
        
        ycc.write(Color4(y, cc.x + 0.5, cc.y + 0.5, 1.0), gid);
    }
    
    //
    // CRT effect kernel
    //
    
    kernel void crt(texture2d<half, access::sample> ycc [[ texture(0) ]], // Luma / Chroma
                    texture2d<half, access::sample> bl0 [[ texture(1) ]], // Bloom (Luma)
                    texture2d<half, access::sample> bl1 [[ texture(2) ]], // Bloom (Chroma 1)
                    texture2d<half, access::sample> bl2 [[ texture(3) ]], // Bloom (Chroma 2)
                    texture2d<half, access::sample> dom [[ texture(4) ]], // Dot Mask
                    texture2d<half, access::write>  out [[ texture(5) ]],
                    constant Uniforms               &u  [[ buffer(0)  ]],
                    sampler                         sam [[ sampler(0) ]],
                    uint2                           gid [[ thread_position_in_grid ]])
    {
        // Normalize gid to [0..1]
        Coord2 uv = (Coord2(gid) + 0.5) / Coord2(out.get_width(), out.get_height());

        // Read source pixel
        Color3 yccColor = sampleYCC(ycc, sam, uv);
        
        // Apply the scanline effect
        if (u.SCANLINES_ENABLE) {
            
            // Compute the relative line number
            uint line = gid.y % (2 * u.SCANLINE_DISTANCE);
            if (line >= u.SCANLINE_DISTANCE) line = 2 * u.SCANLINE_DISTANCE - 1 - line;
            
            // Read image data
            Color3 blurred = sampleYCC(ycc, sam, uv, u.SCANLINE_BLUR);
            yccColor = mix(yccColor, blurred, u.SCANLINE_BLOOM);

            // Modulate intensity bases on the line's individual weight
            float w = u.SCANLINE_WEIGHT[line];
            yccColor.x = remap(float(yccColor.x), 1.0 - w, u.SCANLINE_GAIN, u.SCANLINE_LOSS);
        }
        
        // Apply the bloom effect
        if (u.BLOOM_ENABLE) {

            Color bloom = bl0.sample(sam, uv).x;
            yccColor.x = saturate(yccColor.x + bloom);
        }

        // Convert color from YCC space to RGB space
        Color3 color = YCC2RGB(yccColor, u.PAL);

        // Apply the dot mask effect
        if (u.DOTMASK_ENABLE) {
            
            Color3 mask = sampleRGB(dom, sam, uv, u.DOTMASK_BLUR);
            Color3 gain = min(color, 1 - color) * mask;
            Color3 loose = min(color, 1 - color) * (1 - mask);
            color += u.DOTMASK_GAIN * gain + u.DOTMASK_LOSS * loose;
        }
                
        // Boost brightness and correct gamma
        color = pow(color * u.BRIGHT_BOOST, Color3(1.0 / u.GAMMA_OUTPUT));
        
        out.write(Color4(color, 1.0), gid);
    }

    //
    // Dotmask kernel
    //
    
    kernel void dotMask(texture2d<half, access::sample> input     [[ texture(0) ]],
                        texture2d<half, access::write>  output    [[ texture(1) ]],
                        constant Uniforms               &u        [[ buffer(0)  ]],
                        sampler                         sam       [[ sampler(0) ]],
                        uint2                           gid       [[ thread_position_in_grid ]])
    {
        float2 texSize = float2(input.get_width(), input.get_height());
        uint2 gridSize = uint2(float2(u.DOTMASK_SIZE, u.DOTMASK_SIZE) * texSize);
        float2 uv = (float2(gid % gridSize) + 0.5) / float2(gridSize);

        Color3 color = sampleRGB(input, sam, uv);
        output.write(Color4(color, 1.0), gid);
    }

    //
    // Debug kernel
    //
    
    kernel void debug(texture2d<half, access::sample> fin [[ texture(0) ]],
                      texture2d<half, access::sample> ycc [[ texture(1) ]],
                      texture2d<half, access::sample> yc0 [[ texture(2) ]],
                      texture2d<half, access::sample> yc1 [[ texture(3) ]],
                      texture2d<half, access::sample> yc2 [[ texture(4) ]],
                      texture2d<half, access::sample> bri [[ texture(5) ]],
                      texture2d<half, access::sample> bl0 [[ texture(6) ]],
                      texture2d<half, access::sample> bl1 [[ texture(7) ]],
                      texture2d<half, access::sample> bl2 [[ texture(8) ]],
                      texture2d<half, access::sample> dom [[ texture(9) ]],
                      texture2d<half, access::write>  dst [[ texture(10)]],
                      constant Uniforms               &u  [[ buffer(0)  ]],
                      sampler                         sam [[ sampler(0) ]],
                      uint2                           gid [[ thread_position_in_grid ]])
    {
        // Normalize gid to 0..1 in output texture
        Coord2 uv = (Coord2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
              
        Color3 col;
        switch (u.DEBUG_TEXTURE) {

            case 0: col = sampleRGB(fin, sam, uv); break;
            case 1: col = YCC2RGB(sampleYCC(ycc, sam, uv, u.DEBUG_MIPMAP), u.PAL); break;
            case 2: col = sampleYCC(yc0, sam, uv).xxx; break;
            case 3: col = sampleYCC(yc1, sam, uv).xxx; break;
            case 4: col = sampleYCC(yc2, sam, uv).xxx; break;
            case 5: col = sampleYCC(bri, sam, uv).xxx; break;
            case 6: col = sampleYCC(bl0, sam, uv).xxx; break;
            case 7: col = sampleYCC(bl1, sam, uv).xxx; break;
            case 8: col = sampleYCC(bl2, sam, uv).xxx; break;
            case 9: col = sampleRGB(dom, sam, uv, u.DEBUG_MIPMAP); break;
                                
            default:
                col = Color3(0.0, 0.0, 0.0);
        }
        
       dst.write(Color4(col, 1.0), gid);
    }
}
