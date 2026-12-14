import Accelerate
import AVFoundation
import SwiftUI

/// Picture in Picture shows only the video, never the views drawn over it: while it is active the
/// subtitles are drawn into the frames themselves, by a video composition set on the player item.
/// Everything runs on the CPU, because iOS does not allow GPU work from an app in the background.
enum PiPSubtitles {
    /// nil when the asset can't be composed or libass can't read the script.
    static func composition(for asset: AVAsset, script: Data, offset: Double) async -> AVVideoComposition? {
        guard let renderer = AssRenderer(data: script),
              let base = try? await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset),
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration) else { return nil }
        base.customVideoCompositorClass = SubtitleCompositor.self
        base.instructions = [SubtitleInstruction(timeRange: CMTimeRange(start: .zero, duration: duration),
                                                 trackID: track.trackID, renderer: renderer, offset: offset)]
        return base
    }

    /// WebVTT-only tracks are turned into ASS so that one renderer draws both kinds, placed as SubtitleOverlay does.
    static func script(cues: [SubtitleCue]) -> Data {
        var out = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080
        ScaledBorderAndShadow: yes

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Helvetica,68,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,3,0,2,154,154,76,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
        for cue in cues {
            out += "Dialogue: 0,\(time(cue.start)),\(time(cue.end)),Default,,0,0,0,,\(placement(cue.layout))\(text(cue.text))\n"
        }
        return Data(out.utf8)
    }

    private static func time(_ seconds: Double) -> String {
        let cs = Int((seconds * 100).rounded())
        return String(format: "%d:%02d:%02d.%02d", cs / 360_000, cs / 6_000 % 60, cs / 100 % 60, cs % 100)
    }

    /// \an is the numeric keypad: 1-3 bottom, 4-6 middle, 7-9 top; left to right.
    private static func placement(_ layout: CueLayout?) -> String {
        guard let l = layout else { return "" }
        let column = l.align == .left ? 1 : l.align == .right ? 3 : 2
        // Without a line the cue sits at the bottom.
        let row = l.line == nil ? 0 : l.lineAnchor == .start ? 6 : l.lineAnchor == .center ? 3 : 0
        let x = (l.position ?? (l.align == .left ? 0.04 : l.align == .right ? 0.96 : 0.5)) * 1920
        let y = (l.line ?? 0.93) * 1080
        return "{\\an\(column + row)\\pos(\(Int(x)),\(Int(y)))}"
    }

    private static func text(_ text: AttributedString) -> String {
        var out = ""
        for run in text.runs {
            var tags = ""
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.emphasized) { tags += "\\i1" }
            if run.underlineStyle != nil { tags += "\\u1" }
            if let color = run.foregroundColor {
                let c = color.resolve(in: EnvironmentValues())
                func byte(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
                tags += String(format: "\\c&H%02X%02X%02X&", byte(c.blue), byte(c.green), byte(c.red))
            }
            let plain = String(text[run.range].characters)
                .replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "}", with: "\\}")
                .replacingOccurrences(of: "\n", with: "\\N")
            // {\r} goes back to the style, so one run's tags don't leak into the next.
            out += tags.isEmpty ? plain : "{\(tags)}\(plain){\\r}"
        }
        return out
    }
}

private final class SubtitleInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true   // the picture changes with time even when the source frame doesn't
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let renderer: AssRenderer
    let offset: Double

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, renderer: AssRenderer, offset: Double) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.renderer = renderer
        self.offset = offset
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

private final class SubtitleCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let bgra: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.bgra }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.bgra }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? SubtitleInstruction,
              let source = request.sourceFrame(byTrackID: instruction.trackID),
              let output = request.renderContext.newPixelBuffer() else {
            return request.finish(with: NSError(domain: "PiPSubtitles", code: 1))
        }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
            request.finish(withComposedVideoFrame: output)
        }
        guard let from = CVPixelBufferGetBaseAddress(source), let to = CVPixelBufferGetBaseAddress(output) else { return }
        var input = vImage_Buffer(data: from, height: vImagePixelCount(CVPixelBufferGetHeight(source)),
                                  width: vImagePixelCount(CVPixelBufferGetWidth(source)), rowBytes: CVPixelBufferGetBytesPerRow(source))
        var target = vImage_Buffer(data: to, height: vImagePixelCount(CVPixelBufferGetHeight(output)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(output)), rowBytes: CVPixelBufferGetBytesPerRow(output))
        if input.width == target.width, input.height == target.height {
            vImageCopyBuffer(&input, &target, 4, vImage_Flags(kvImageNoFlags))
        } else {
            vImageScale_ARGB8888(&input, &target, nil, vImage_Flags(kvImageNoFlags))
        }
        CVBufferPropagateAttachments(source, output)
        let ms = Int64(((request.compositionTime.seconds - instruction.offset) * 1000).rounded())
        instruction.renderer.blend(ms: ms, intoBGRA: to.assumingMemoryBound(to: UInt8.self), width: Int(target.width),
                                   height: Int(target.height), bytesPerRow: target.rowBytes)
    }
}
