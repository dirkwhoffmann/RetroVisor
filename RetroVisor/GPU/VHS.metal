// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

#include "MathToolbox.metal"
#include "ColorToolbox.metal"

using namespace metal;

/* Emulates a picture that has been recorded and played back by a VHS recorder.
 *
 * The recorder splits the picture into luma and chroma. Both are stored with a
 * limited bandwidth, which is particularly low for chroma. This is done in three
 * steps:
 *
 *   1. The 'record' kernel converts the picture to YIQ. It also displaces the
 *      lines, because the tape doesn't run at a perfectly constant speed.
 *   2. Two blur filters limit the bandwidth of luma and chroma (see VHS.swift).
 *   3. The 'playback' kernel puts both signals together and adds tape noise.
 *
 * All sizes are relative to the picture. Hence, the effect looks the same in
 * all window sizes and on all displays.
 */

namespace vhs {

    struct Uniforms {

        float COLOR_BLEED;
        float COLOR_DELAY;
        float SOFTNESS;
        float SHARPENING;
        float JITTER;
        float NOISE;
        float HEAD_SWITCHING;
        uint  FRAME;
    };

    // Number of visible lines in a field and in a frame
    constant constexpr float FIELD_LINES = 240.0;
    constant constexpr float FRAME_LINES = 480.0;

    // Height of the distorted area at the bottom where the recorder switches heads
    constant constexpr float SWITCH_AREA = 7.0 / FIELD_LINES;

    //
    // Random numbers
    //

    // Scrambles the bits of a number (finalizer of MurmurHash3, public domain)
    inline uint scramble(uint x) {

        x ^= x >> 16; x *= 0x85EBCA6B;
        x ^= x >> 13; x *= 0xC2B2AE35;
        x ^= x >> 16;
        return x;
    }

    // Returns a random number between -1 and 1 for a grid point
    inline float random(int x, int y, uint seed) {

        uint value = scramble(uint(x) + scramble(uint(y) + scramble(seed)));
        return float(value >> 8) / float(0x7FFFFF) - 1.0;
    }

    // Connects the random numbers of a row by a smooth curve
    inline float smoothRandom(float x, int y, uint seed) {

        int cell = int(floor(x));
        return mix(random(cell, y, seed), random(cell + 1, y, seed), smoothstep(0.0, 1.0, fract(x)));
    }

    // Returns the position within the head switching area (0 = above, 1 = bottom)
    inline float switchArea(float y) {

        return saturate((y - 1.0 + SWITCH_AREA) / SWITCH_AREA);
    }

    //
    // Step 1: Recording
    //

    kernel void record(texture2d<half, access::sample> src  [[ texture(0) ]],
                       texture2d<half, access::write>  dst  [[ texture(1) ]],
                       constant Uniforms               &u   [[ buffer(0)  ]],
                       sampler                         sam  [[ sampler(0) ]],
                       uint2                           gid  [[ thread_position_in_grid ]])
    {
        Coord2 uv = (Coord2(gid) + 0.5) / Coord2(dst.get_width(), dst.get_height());
        int line = int(uv.y * FIELD_LINES);

        // Slow speed variations bend the picture. The bends change every 16 frames.
        uint period = u.FRAME / 16;
        float bend = mix(smoothRandom(uv.y * 5.0, period, 1),
                         smoothRandom(uv.y * 5.0, period + 1, 1),
                         float(u.FRAME % 16) / 16.0);

        // Fast speed variations displace single lines
        float shake = random(line, u.FRAME, 2);
        float shift = u.JITTER * (0.006 * bend + 0.0015 * shake);

        // Below the head switching point, the lines are out of sync
        float area = switchArea(uv.y);
        shift += u.HEAD_SWITCHING * area * (0.08 * area + 0.02 * random(line, u.FRAME, 3));

        Color3 rgb = src.sample(sam, Coord2(uv.x + shift, uv.y)).rgb;
        dst.write(Color4(RGB2YIQ(rgb), 1.0), gid);
    }

    //
    // Step 3: Playback
    //

    kernel void playback(texture2d<half, access::sample> luma   [[ texture(0) ]],
                         texture2d<half, access::sample> chroma [[ texture(1) ]],
                         texture2d<half, access::write>  dst    [[ texture(2) ]],
                         constant Uniforms               &u     [[ buffer(0)  ]],
                         sampler                         sam    [[ sampler(0) ]],
                         uint2                           gid    [[ thread_position_in_grid ]])
    {
        Coord2 uv = (Coord2(gid) + 0.5) / Coord2(dst.get_width(), dst.get_height());

        // Exaggerate edges in the luma signal to compensate for the lost details
        Coord2 reach = Coord2(0.003, 0.0);
        float Y = luma.sample(sam, uv).x;
        float sides = 0.5 * (luma.sample(sam, uv - reach).x + luma.sample(sam, uv + reach).x);
        Y += u.SHARPENING * (Y - sides);

        // The chroma signal arrives late, which moves the colors to the right
        float2 IQ = float2(chroma.sample(sam, Coord2(uv.x - 0.012 * u.COLOR_DELAY, uv.y)).yz);

        // Luma noise appears as fine grain, chroma noise as short streaks
        int line = int(uv.y * FRAME_LINES);
        Y  += u.NOISE * 0.10 * smoothRandom(uv.x * 400.0, line, u.FRAME * 4);
        IQ += u.NOISE * 0.06 * float2(smoothRandom(uv.x * 25.0, line / 2, u.FRAME * 4 + 1),
                                      smoothRandom(uv.x * 25.0, line / 2, u.FRAME * 4 + 2));

        // The signal is weak while the recorder switches heads
        float area = switchArea(uv.y);
        Y += u.HEAD_SWITCHING * area * 0.4 * smoothRandom(uv.x * 60.0, line, u.FRAME * 4 + 3);

        dst.write(Color4(YIQ2RGB(Color3(Y, IQ.x, IQ.y)), 1.0), gid);
    }
}
