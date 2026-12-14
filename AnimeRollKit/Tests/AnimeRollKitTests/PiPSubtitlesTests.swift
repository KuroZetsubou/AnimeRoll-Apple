import AVFoundation
import XCTest
@testable import AnimeRollKit

final class PiPSubtitlesTests: XCTestCase {
    /// A black video is composed with a cue from 1 s to 2 s: the frame at 1.5 s must hold white text, the one at 0.5 s none.
    func testCuesAreDrawnIntoTheFrames() async throws {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: ffmpeg), "needs ffmpeg for the sample video")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pip-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-f", "lavfi", "-i", "color=black:s=1280x720:r=24:d=3", "-pix_fmt", "yuv420p", url.path]
        try p.run(); p.waitUntilExit()

        let asset = AVURLAsset(url: url)
        let script = PiPSubtitles.script(cues: WebVTT.parse("WEBVTT\n\n00:01.000 --> 00:02.000\n<i>Ciao</i> mondo"))
        let composed = await PiPSubtitles.composition(for: asset, script: script, offset: 0)
        let composition = try XCTUnwrap(composed)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        func brightPixels(at seconds: Double) async throws -> Int {
            let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
            var pixels = [UInt8](repeating: 0, count: image.width * image.height)
            pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                    .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return pixels.filter { $0 > 200 }.count
        }
        let during = try await brightPixels(at: 1.5)
        let before = try await brightPixels(at: 0.5)
        XCTAssertGreaterThan(during, 500)
        XCTAssertEqual(before, 0)
    }
}
