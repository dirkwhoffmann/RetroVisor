// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import Foundation

/* Keeps the user's settings between two sessions.
 *
 * Shader settings are only stored if they differ from the default. Hence, users
 * benefit from improved defaults in later versions. Stored values that don't
 * make sense are ignored, because they could prevent the app from starting.
 *
 * The settings of the texture debugger are not stored.
 */
@MainActor
enum UserSettings {

    static var defaults = UserDefaults.standard

    // The shader settings at startup
    private static var original: [String: [String: String]] = [:]

    // Prevents saving before the settings have been loaded
    private static var loaded = false

    // Returns all settings of a shader in a flat list
    private static func values(of shader: Shader) -> [String: String] {

        let all = shader.dictionary.values.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
        return all.filter { !$0.key.hasPrefix("DEBUG_") }
    }

    static func save() {

        if !loaded { return }

        // Shaders
        let library = ShaderLibrary.shared
        var shaders: [String: [String: String]] = [:]
        for shader in library.shaders {

            let changed = values(of: shader).filter { original[shader.name]?[$0.key] != $0.value }
            if !changed.isEmpty { shaders[shader.name] = changed }
        }
        defaults.set(library.currentShader.name, forKey: "Shader")
        defaults.set(shaders, forKey: "ShaderSettings")

        // Capture engine
        let streamer = app.streamer.settings
        defaults.set(["fpsMode": streamer.fpsMode.rawValue,
                      "fps": streamer.fps,
                      "queueDepth": streamer.queueDepth,
                      "captureMode": streamer.captureMode.rawValue], forKey: "Streamer")

        // Resampler
        if let uniforms = app.windowController?.metalView?.uniforms {

            defaults.set(["filter": Int(uniforms.resample),
                          "x": Int(uniforms.resampleX),
                          "y": Int(uniforms.resampleY)], forKey: "Resampler")
        }

        // Recorder
        let recorder = app.recorder.settings
        defaults.set(["videoType": recorder.videoType.rawValue,
                      "codec": recorder.codec.rawValue,
                      "width": Double(recorder.size.rawValue.width),
                      "height": Double(recorder.size.rawValue.height),
                      "customSize": !recorder.size.shadowed,
                      "quality": Double(recorder.quality.rawValue),
                      "customQuality": !recorder.quality.shadowed,
                      "bitRate": recorder.bitRate.rawValue,
                      "customBitRate": !recorder.bitRate.shadowed,
                      "audioFormat": recorder.audioFormat.rawValue,
                      "audioSampleRate": recorder.audioSampleRate.rawValue,
                      "customAudioSampleRate": !recorder.audioSampleRate.shadowed,
                      "audioBitRate": recorder.audioBitRate.rawValue,
                      "customAudioBitRate": !recorder.audioBitRate.shadowed], forKey: "Recorder")
    }

    static func load() {

        if loaded { return }
        loaded = true

        // Shaders
        let library = ShaderLibrary.shared
        let shaders = defaults.dictionary(forKey: "ShaderSettings") ?? [:]
        for shader in library.shaders {

            original[shader.name] = values(of: shader)
            for (key, value) in shaders[shader.name] as? [String: String] ?? [:] {
                restore(key, value, in: shader)
            }
        }
        if let index = library.shaders.firstIndex(where: { $0.name == defaults.string(forKey: "Shader") }) {
            library.selectShader(at: index)
        }

        // Capture engine
        let streamer = defaults.dictionary(forKey: "Streamer") ?? [:]
        read(streamer, "fpsMode") { StreamerSettings.FpsMode(rawValue: $0).map { app.streamer.settings.fpsMode = $0 } }
        read(streamer, "fps", 1...240) { app.streamer.settings.fps = $0 }
        read(streamer, "queueDepth", 3...8) { app.streamer.settings.queueDepth = $0 }
        read(streamer, "captureMode") { StreamerSettings.CaptureMode(rawValue: $0).map { app.streamer.settings.captureMode = $0 } }

        // Resampler
        if let view = app.windowController?.metalView {

            let resampler = defaults.dictionary(forKey: "Resampler") ?? [:]
            read(resampler, "filter", 0...1) { view.uniforms.resample = Int32($0) }
            read(resampler, "x", 1...4) { view.uniforms.resampleX = Int32($0) }
            read(resampler, "y", 1...4) { view.uniforms.resampleY = Int32($0) }
        }

        // Recorder
        typealias RS = RecorderSettings
        var settings = app.recorder.settings
        let recorder = defaults.dictionary(forKey: "Recorder") ?? [:]
        read(recorder, "videoType") { RS.VideoType(rawValue: $0).map { settings.videoType = $0 } }
        read(recorder, "codec") { RS.VideoCodec(rawValue: $0).map { settings.codec = $0 } }
        read(recorder, "width", 160...3840) { settings.size.rawValue.width = CGFloat($0) }
        read(recorder, "height", 120...2160) { settings.size.rawValue.height = CGFloat($0) }
        read(recorder, "bitRate", 500_000...68_000_000) { settings.bitRate.rawValue = $0 }
        read(recorder, "audioFormat") { RS.AudioFormat(rawValue: $0).map { settings.audioFormat = $0 } }
        read(recorder, "audioSampleRate", 8_000...96_000) { settings.audioSampleRate.rawValue = $0 }
        read(recorder, "audioBitRate", 32_000...320_000) { settings.audioBitRate.rawValue = $0 }
        if let quality = recorder["quality"] as? Double, (0...1).contains(quality) {
            settings.quality.rawValue = CGFloat(quality)
        }

        // Only use a custom size if it is valid (the default is empty)
        let validSize = settings.size.rawValue.width > 0 && settings.size.rawValue.height > 0
        if let custom = recorder["customSize"] as? Bool { settings.size.shadowed = !custom || !validSize }
        if let custom = recorder["customQuality"] as? Bool { settings.quality.shadowed = !custom }
        if let custom = recorder["customBitRate"] as? Bool { settings.bitRate.shadowed = !custom }
        if let custom = recorder["customAudioSampleRate"] as? Bool { settings.audioSampleRate.shadowed = !custom }
        if let custom = recorder["customAudioBitRate"] as? Bool { settings.audioBitRate.shadowed = !custom }
        app.recorder.settings = settings
    }

    // Passes on a stored number if it is valid
    private static func read(_ dict: [String: Any], _ key: String,
                             _ range: ClosedRange<Int> = 0...100, _ set: (Int) -> Void) {

        if let value = dict[key] as? Int, range.contains(value) { set(value) }
    }

    // Restores a single shader setting if the stored value is valid
    private static func restore(_ key: String, _ string: String, in shader: Shader) {

        guard let setting = shader.findSetting(key: key), let value = Float(string), value.isFinite else { return }

        if setting.enableKey == key {

            setting.enabled = value != 0

        } else if setting.valueKey == key {

            if let items = setting.items, !items.contains(where: { Float($0.1) == value }) { return }
            if let range = setting.range, value < Float(range.lowerBound) || value > Float(range.upperBound) { return }
            setting.floatValue = value
        }
    }
}
