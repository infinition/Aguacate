import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

public enum MediaClassifier {
    public static let staticImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "bmp", "ico", "tif", "tiff", "svg", "icns"
    ]
    public static let gifExtensions: Set<String> = ["gif"]
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm"]

    public static func classify(url: URL) -> BoardItemKind? {
        let ext = url.pathExtension.lowercased()
        if gifExtensions.contains(ext) { return .gif }
        if videoExtensions.contains(ext) { return .video }
        if staticImageExtensions.contains(ext) { return .image }
        return nil
    }

    /// Pairs `.heic`/`.jpg` files with sibling `.mov` files sharing the same filename stem as Live Photos
    /// (same pattern used by LiveFrame).
    public static func pairLivePhotos(urls: [URL]) -> [(primary: URL, pairedVideo: URL?, kind: BoardItemKind)] {
        var movByStem: [String: URL] = [:]
        var consumedMovs = Set<URL>()

        for url in urls where url.pathExtension.lowercased() == "mov" {
            let key = url.deletingPathExtension().path.lowercased()
            movByStem[key] = url
        }

        var result: [(primary: URL, pairedVideo: URL?, kind: BoardItemKind)] = []

        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ext == "heic" || ext == "heif" || ext == "jpg" || ext == "jpeg" {
                let stemKey = url.deletingPathExtension().path.lowercased()
                if let paired = movByStem[stemKey] {
                    consumedMovs.insert(paired)
                    result.append((url, paired, .livePhoto))
                    continue
                }
                // Also check sibling .MOV/.mov on disk if user dropped only the HEIC photo
                let siblingLower = url.deletingPathExtension().appendingPathExtension("mov")
                let siblingUpper = url.deletingPathExtension().appendingPathExtension("MOV")
                if FileManager.default.fileExists(atPath: siblingLower.path) {
                    result.append((url, siblingLower, .livePhoto))
                    continue
                } else if FileManager.default.fileExists(atPath: siblingUpper.path) {
                    result.append((url, siblingUpper, .livePhoto))
                    continue
                }
            }
            if let kind = classify(url: url) {
                result.append((url, nil, kind))
            }
        }

        return result.filter { !consumedMovs.contains($0.primary) }
    }
}

public struct GIFFrameSequence: Sendable {
    public let frames: [CGImage]
    public let durations: [TimeInterval]
}

/// Memory-conscious LRU media cache using ImageIO downsampling and on-demand AVAsset posters.
@MainActor
public final class MediaLoader {
    public static let shared = MediaLoader()

    private let imageCache = NSCache<NSString, NSImage>()
    private let gifCache = NSCache<NSString, AnyObject>()
    private let aspectCache = NSCache<NSString, NSValue>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {
        imageCache.countLimit = 140
        imageCache.totalCostLimit = 180 * 1_048_576
        gifCache.countLimit = 12
    }

    public func clearCache() {
        imageCache.removeAllObjects()
        gifCache.removeAllObjects()
        aspectCache.removeAllObjects()
    }

    public func naturalSize(for url: URL, kind: BoardItemKind) -> CGSize {
        let key = url.path as NSString
        if let cached = aspectCache.object(forKey: key)?.sizeValue {
            return cached
        }

        var resolved = CGSize(width: 320, height: 240)
        if kind == .video {
            let asset = AVURLAsset(url: url)
            if let track = asset.tracks(withMediaType: .video).first {
                let sz = track.naturalSize.applying(track.preferredTransform)
                if abs(sz.width) > 10 && abs(sz.height) > 10 {
                    resolved = CGSize(width: abs(sz.width), height: abs(sz.height))
                }
            }
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
                  let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
                  w > 1, h > 1 {
            let orient = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
            if orient >= 5 && orient <= 8 {
                resolved = CGSize(width: h, height: w)
            } else {
                resolved = CGSize(width: w, height: h)
            }
        } else if let img = NSImage(contentsOf: url), img.size.width > 1, img.size.height > 1 {
            resolved = img.size
        }

        aspectCache.setObject(NSValue(size: resolved), forKey: key)
        return resolved
    }

    /// Loads a downsampled LOD image sized to `maxPixelSize` so zoomed-out boards stay low in RAM.
    /// Optionally returns a cached desaturated grayscale copy for PureRef value-checking.
    public func loadPreviewImage(url: URL, kind: BoardItemKind, maxPixelSize: Int = 960, grayscale: Bool = false) -> NSImage? {
        let bucket = max(256, ((maxPixelSize + 255) / 256) * 256)
        let cacheKey = "\(url.path)#\(bucket)#\(grayscale ? "g" : "c")" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }

        let base: NSImage?
        if grayscale {
            base = loadPreviewImage(url: url, kind: kind, maxPixelSize: bucket, grayscale: false)
        } else if kind == .video {
            base = generateVideoPoster(url: url, maxPixelSize: bucket)
        } else if url.pathExtension.lowercased() == "svg" || url.pathExtension.lowercased() == "ico" {
            base = NSImage(contentsOf: url)
        } else {
            base = loadDownsampledImage(url: url, maxPixelSize: bucket) ?? NSImage(contentsOf: url)
        }

        let loaded: NSImage?
        if grayscale, let base {
            loaded = convertToGrayscale(base) ?? base
        } else {
            loaded = base
        }

        if let loaded {
            let cost = bucket * bucket * 4
            imageCache.setObject(loaded, forKey: cacheKey, cost: cost)
        }
        return loaded
    }

    private func convertToGrayscale(_ image: NSImage) -> NSImage? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let ciInput = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIPhotoEffectMono") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        guard let out = filter.outputImage,
              let outCG = ciContext.createCGImage(out, from: out.extent) else {
            return nil
        }
        return NSImage(cgImage: outCG, size: image.size)
    }

    /// Extracts GIF frames on demand only while the user hovers over a GIF card.
    public func loadGIFSequence(url: URL, maxPixelSize: Int = 640) -> GIFFrameSequence? {
        let key = url.path as NSString
        if let box = gifCache.object(forKey: key) as? Box<GIFFrameSequence> {
            return box.value
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }

        let limit = min(count, 120)
        var frames: [CGImage] = []
        var durations: [TimeInterval] = []
        frames.reserveCapacity(limit)
        durations.reserveCapacity(limit)

        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]

        for i in 0..<limit {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, i, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, i, nil) else {
                continue
            }
            var delay: TimeInterval = 0.08
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                if let unclamped = gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
                    delay = unclamped
                } else if let clamped = gifDict[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
                    delay = clamped
                }
            }
            frames.append(cg)
            durations.append(max(0.02, delay))
        }

        guard !frames.isEmpty else { return nil }
        let seq = GIFFrameSequence(frames: frames, durations: durations)
        gifCache.setObject(Box(seq), forKey: key)
        return seq
    }

    private func loadDownsampledImage(url: URL, maxPixelSize: Int) -> NSImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func generateVideoPoster(url: URL, maxPixelSize: Int) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return nil
    }
}

private final class Box<T>: NSObject {
    let value: T
    init(_ value: T) { self.value = value }
}
