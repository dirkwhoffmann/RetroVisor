// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import MetalKit
import MetalPerformanceShaders

@MainActor
final class VHS: Shader {

    struct Uniforms {

        var COLOR_BLEED: Float
        var COLOR_DELAY: Float
        var SOFTNESS: Float
        var SHARPENING: Float
        var JITTER: Float
        var NOISE: Float
        var HEAD_SWITCHING: Float
        var FRAME: UInt32

        static let defaults = Uniforms(

            COLOR_BLEED: 0.5,
            COLOR_DELAY: 0.3,
            SOFTNESS: 0.4,
            SHARPENING: 0.5,
            JITTER: 0.15,
            NOISE: 0.3,
            HEAD_SWITCHING: 0.3,
            FRAME: 0
        )
    }

    var uniforms = Uniforms.defaults

    // Textures (in YIQ format)
    var yiq: MTLTexture!    // Recorded picture
    var lum: MTLTexture!    // Picture with limited luma bandwidth
    var chr: MTLTexture!    // Picture with limited chroma bandwidth

    // Filters
    var recorder = RecordFilter(sampler: ShaderLibrary.linear)
    var player = PlaybackFilter(sampler: ShaderLibrary.linear)
    var lumaFilter = BlurFilter()
    var chromaFilter = BlurFilter()

    init() {

        super.init(name: "VHS")

        lumaFilter.blurType = .tent
        chromaFilter.blurType = .tent

        settings = [

            Group(title: "Tape", [
                ShaderSetting(
                    title: "Color Bleeding",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "COLOR_BLEED",
                        get: { [unowned self] in self.uniforms.COLOR_BLEED },
                        set: { [unowned self] in self.uniforms.COLOR_BLEED = $0 })),

                ShaderSetting(
                    title: "Color Delay",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "COLOR_DELAY",
                        get: { [unowned self] in self.uniforms.COLOR_DELAY },
                        set: { [unowned self] in self.uniforms.COLOR_DELAY = $0 })),

                ShaderSetting(
                    title: "Softness",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "SOFTNESS",
                        get: { [unowned self] in self.uniforms.SOFTNESS },
                        set: { [unowned self] in self.uniforms.SOFTNESS = $0 })),

                ShaderSetting(
                    title: "Sharpening",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "SHARPENING",
                        get: { [unowned self] in self.uniforms.SHARPENING },
                        set: { [unowned self] in self.uniforms.SHARPENING = $0 })),

                ShaderSetting(
                    title: "Line Jitter",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "JITTER",
                        get: { [unowned self] in self.uniforms.JITTER },
                        set: { [unowned self] in self.uniforms.JITTER = $0 })),

                ShaderSetting(
                    title: "Noise",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "NOISE",
                        get: { [unowned self] in self.uniforms.NOISE },
                        set: { [unowned self] in self.uniforms.NOISE = $0 })),

                ShaderSetting(
                    title: "Head Switching",
                    range: 0.0...1.0, step: 0.01,
                    value: Binding(
                        key: "HEAD_SWITCHING",
                        get: { [unowned self] in self.uniforms.HEAD_SWITCHING },
                        set: { [unowned self] in self.uniforms.HEAD_SWITCHING = $0 }))
            ])
        ]
    }

    override func revertToPreset(nr: Int) {

        uniforms = Uniforms.defaults
    }

    func updateTextures(out output: MTLTexture) {

        let (W, H) = (output.width, output.height)

        if yiq?.width != W || yiq?.height != H {

            // Chroma values can be negative
            yiq = Shader.makeTexture("yiq", width: W, height: H, pixelFormat: .rgba16Float)
            lum = Shader.makeTexture("lum", width: W, height: H, pixelFormat: .rgba16Float)
            chr = Shader.makeTexture("chr", width: W, height: H, pixelFormat: .rgba16Float)
        }
    }

    override func apply(commandBuffer: MTLCommandBuffer,
                        in input: MTLTexture, out output: MTLTexture, rect: CGRect) {

        updateTextures(out: output)

        // Keep the tape running
        uniforms.FRAME &+= 1

        // Convert to YIQ and displace the lines
        recorder!.apply(commandBuffer: commandBuffer,
                        textures: [input, yiq],
                        options: &uniforms,
                        length: MemoryLayout<Uniforms>.stride)

        // Limit the horizontal resolution (much more for chroma than for luma)
        let width = Float(output.width)
        lumaFilter.blurSize = (0.008 * width * uniforms.SOFTNESS, 1.0)
        lumaFilter.apply(commandBuffer: commandBuffer, in: yiq, out: lum)
        chromaFilter.blurSize = (0.06 * width * uniforms.COLOR_BLEED, 1.0)
        chromaFilter.apply(commandBuffer: commandBuffer, in: yiq, out: chr)

        // Recombine both signals and add noise
        player!.apply(commandBuffer: commandBuffer,
                      textures: [lum, chr, output],
                      options: &uniforms,
                      length: MemoryLayout<Uniforms>.stride)
    }
}

extension VHS {

    class RecordFilter: Kernel {

        convenience init?(sampler: MTLSamplerState) {

            self.init(name: "vhs::record", sampler: sampler)
        }
    }

    class PlaybackFilter: Kernel {

        convenience init?(sampler: MTLSamplerState) {

            self.init(name: "vhs::playback", sampler: sampler)
        }
    }
}
