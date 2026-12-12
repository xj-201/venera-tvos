import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// Cross-platform RGBA pixel image buffer backing Venera's `Image` JS class
/// (`copyRange`, `copyAndRotate90`, `fillImageAt`, `fillImageRangeAt`, `Image.empty`).
public final class PixelImageBuffer {
    public let width: Int
    public let height: Int
    /// Row-major RGBA8888 pixels (4 bytes per pixel).
    public var bytes: [UInt8]
    /// Bumped by in-place fills so callers can tell whether pixels really changed.
    var revision: UInt64 = 0

    /// Shared cap for every allocation path: 67,108,864 px (256 MiB of RGBA8888).
    public static let maxPixelCount = 64 * 1024 * 1024

    public init(width: Int, height: Int, bytes: [UInt8]) throws {
        let expected = try Self.validatedByteCount(width: width, height: height)
        guard bytes.count == expected else {
            throw AppError.imageLoadFailed(
                "Pixel buffer length mismatch (\(bytes.count) != \(expected))."
            )
        }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public static func empty(width: Int, height: Int) throws -> PixelImageBuffer {
        let byteCount = try validatedByteCount(width: width, height: height)
        return try PixelImageBuffer(
            width: width,
            height: height,
            bytes: [UInt8](repeating: 0, count: byteCount)
        )
    }

    /// Validates dimensions against the shared pixel budget and returns the exact
    /// RGBA8888 byte count. Every multiply/add in this file funnels through here or
    /// through `checkedAdd` / `checkedMultiply`, so hostile dimensions fail with an
    /// error instead of trapping on overflow or allocating an unbounded buffer.
    public static func validatedByteCount(width: Int, height: Int) throws -> Int {
        guard width > 0, height > 0 else {
            throw AppError.imageLoadFailed("Image dimensions must be positive (\(width)x\(height)).")
        }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow, pixels > 0, pixels <= maxPixelCount else {
            throw AppError.imageLoadFailed("Image dimensions exceed pixel budget (\(width)x\(height)).")
        }
        let (byteCount, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !byteOverflow else {
            throw AppError.imageLoadFailed("Pixel buffer byte count overflow.")
        }
        return byteCount
    }

    private static func checkedAdd(_ a: Int, _ b: Int, _ reason: String) throws -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        guard !overflow else {
            throw AppError.imageLoadFailed("\(reason): integer overflow.")
        }
        return sum
    }

    private static func checkedMultiply(_ a: Int, _ b: Int, _ reason: String) throws -> Int {
        let (product, overflow) = a.multipliedReportingOverflow(by: b)
        guard !overflow else {
            throw AppError.imageLoadFailed("\(reason): integer overflow.")
        }
        return product
    }

    public func copyRange(x: Int, y: Int, width: Int, height: Int) throws -> PixelImageBuffer {
        guard x >= 0, y >= 0, width > 0, height > 0 else {
            throw AppError.imageLoadFailed(
                "copyRange out of bounds: (\(x), \(y), \(width), \(height)) on \(self.width)x\(self.height)"
            )
        }
        let xEnd = try Self.checkedAdd(x, width, "copyRange horizontal range")
        let yEnd = try Self.checkedAdd(y, height, "copyRange vertical range")
        guard xEnd <= self.width, yEnd <= self.height else {
            throw AppError.imageLoadFailed(
                "copyRange out of bounds: (\(x), \(y), \(width), \(height)) on \(self.width)x\(self.height)"
            )
        }
        let resultByteCount = try Self.validatedByteCount(width: width, height: height)
        var result = [UInt8](repeating: 0, count: resultByteCount)
        let srcStride = try Self.checkedMultiply(self.width, 4, "copyRange source stride")
        let dstStride = try Self.checkedMultiply(width, 4, "copyRange destination stride")
        let xBytes = try Self.checkedMultiply(x, 4, "copyRange source x offset")
        for row in 0..<height {
            let srcRow = try Self.checkedAdd(y, row, "copyRange source row")
            let srcRowStart = try Self.checkedMultiply(srcRow, srcStride, "copyRange source row offset")
            let srcStart = try Self.checkedAdd(srcRowStart, xBytes, "copyRange source offset")
            let srcEnd = try Self.checkedAdd(srcStart, dstStride, "copyRange source range")
            let dstStart = try Self.checkedMultiply(row, dstStride, "copyRange destination offset")
            let dstEnd = try Self.checkedAdd(dstStart, dstStride, "copyRange destination range")
            result.replaceSubrange(dstStart..<dstEnd, with: bytes[srcStart..<srcEnd])
        }
        return try PixelImageBuffer(width: width, height: height, bytes: result)
    }

    public func copyAndRotate90() throws -> PixelImageBuffer {
        let byteCount = try Self.validatedByteCount(width: width, height: height)
        var result = [UInt8](repeating: 0, count: byteCount)
        let newWidth = height
        for row in 0..<height {
            for col in 0..<width {
                let srcRow = try Self.checkedMultiply(row, width, "rotate source row")
                let srcPixel = try Self.checkedAdd(srcRow, col, "rotate source pixel")
                let srcOffset = try Self.checkedMultiply(srcPixel, 4, "rotate source offset")
                let dstCol = height - row - 1
                let dstRow = try Self.checkedMultiply(col, newWidth, "rotate destination row")
                let dstPixel = try Self.checkedAdd(dstRow, dstCol, "rotate destination pixel")
                let dstOffset = try Self.checkedMultiply(dstPixel, 4, "rotate destination offset")
                let srcEnd = try Self.checkedAdd(srcOffset, 4, "rotate source range")
                let dstEnd = try Self.checkedAdd(dstOffset, 4, "rotate destination range")
                result.replaceSubrange(dstOffset..<dstEnd, with: bytes[srcOffset..<srcEnd])
            }
        }
        return try PixelImageBuffer(width: height, height: width, bytes: result)
    }

    public func fillImageAt(x: Int, y: Int, source: PixelImageBuffer) throws {
        try fillImageRangeAt(
            x: x,
            y: y,
            source: source,
            srcX: 0,
            srcY: 0,
            width: source.width,
            height: source.height
        )
    }

    public func fillImageRangeAt(
        x: Int,
        y: Int,
        source: PixelImageBuffer,
        srcX: Int,
        srcY: Int,
        width: Int,
        height: Int
    ) throws {
        guard x >= 0, y >= 0, srcX >= 0, srcY >= 0, width >= 0, height >= 0 else {
            throw AppError.imageLoadFailed("fillImageRangeAt has negative coordinates or size.")
        }
        let xEnd = try Self.checkedAdd(x, width, "fill destination horizontal range")
        let yEnd = try Self.checkedAdd(y, height, "fill destination vertical range")
        let srcXEnd = try Self.checkedAdd(srcX, width, "fill source horizontal range")
        let srcYEnd = try Self.checkedAdd(srcY, height, "fill source vertical range")
        guard xEnd <= self.width, yEnd <= self.height,
              srcXEnd <= source.width, srcYEnd <= source.height else {
            throw AppError.imageLoadFailed("fillImageRangeAt out of bounds.")
        }
        if width == 0 || height == 0 { return }
        let dstStride = try Self.checkedMultiply(self.width, 4, "fill destination stride")
        let srcStride = try Self.checkedMultiply(source.width, 4, "fill source stride")
        let copyBytes = try Self.checkedMultiply(width, 4, "fill row byte count")
        let xBytes = try Self.checkedMultiply(x, 4, "fill destination x offset")
        let srcXBytes = try Self.checkedMultiply(srcX, 4, "fill source x offset")
        for row in 0..<height {
            let dstRow = try Self.checkedAdd(y, row, "fill destination row")
            let dstRowStart = try Self.checkedMultiply(dstRow, dstStride, "fill destination row offset")
            let dstStart = try Self.checkedAdd(dstRowStart, xBytes, "fill destination offset")
            let srcRow = try Self.checkedAdd(srcY, row, "fill source row")
            let srcRowStart = try Self.checkedMultiply(srcRow, srcStride, "fill source row offset")
            let srcStart = try Self.checkedAdd(srcRowStart, srcXBytes, "fill source offset")
            let dstEnd = try Self.checkedAdd(dstStart, copyBytes, "fill destination range")
            let srcEnd = try Self.checkedAdd(srcStart, copyBytes, "fill source range")
            bytes.replaceSubrange(dstStart..<dstEnd, with: source.bytes[srcStart..<srcEnd])
        }
        revision &+= 1
    }

    #if canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)
    /// Reads pixel dimensions from image metadata *before* asking ImageIO to fully
    /// decode any frame. A tiny compressed payload declaring a huge canvas is
    /// rejected here, so a pixel bomb never reaches `CGImageSourceCreateImageAtIndex`.
    public static func decode(from data: Data) throws -> PixelImageBuffer {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw AppError.imageLoadFailed("Unable to decode image data.")
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw AppError.imageLoadFailed("Unable to read image dimensions before decoding.")
        }
        _ = try validatedByteCount(width: pixelWidth, height: pixelHeight)

        guard let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw AppError.imageLoadFailed("Unable to decode image data.")
        }
        let width = cgImage.width
        let height = cgImage.height
        let byteCount = try validatedByteCount(width: width, height: height)
        let rowBytes = try checkedMultiply(width, 4, "decode bytes per row")
        var rgba = [UInt8](repeating: 0, count: byteCount)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = rgba.withUnsafeMutableBytes({ pointer in
            CGContext(
                data: pointer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        }) else {
            throw AppError.imageLoadFailed("Failed to allocate RGBA CGContext.")
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return try PixelImageBuffer(width: width, height: height, bytes: rgba)
    }

    public func encodePNG() throws -> Data {
        let rowBytes = try Self.checkedMultiply(width, 4, "encodePNG bytes per row")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let dataCopy = Data(bytes)
        guard let provider = CGDataProvider(data: dataCopy as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: rowBytes,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw AppError.imageLoadFailed("Failed to construct CGImage.")
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw AppError.imageLoadFailed("Failed to create PNG image destination.")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw AppError.imageLoadFailed("Failed to finalize PNG encoding.")
        }
        return mutableData as Data
    }
    #endif
}

/// Executes `ImageLoadingConfig.modifyImage` scripts inside an isolated `JSContext`.
public enum ImageManipulationBridge {
    #if canImport(JavaScriptCore)
    private final class LockedErrorBox: @unchecked Sendable {
        private let lock = NSLock()
        private var message: String?

        func set(_ value: String) {
            lock.lock()
            message = value
            lock.unlock()
        }

        func take() -> String? {
            lock.lock()
            defer { lock.unlock() }
            let current = message
            message = nil
            return current
        }
    }

    /// Suspension-based bounded gate replacing the old unbounded `Task.detached`.
    /// - Limit: at most `limit` isolated JSVirtualMachines / RGBA copies coexist.
    /// - Waiting: callers suspend on a continuation queue (no thread blocking).
    /// - Cancellation: checked on entry and again after acquiring a slot; a
    ///   cancelled waiter is still handed a slot in order and throws before work.
    /// - Release: `defer` inside `run`, so the slot returns on success and on throw;
    ///   `autoreleasepool` in `performModification` frees VM-owned objects promptly.
    private actor ImageModificationGate {
        private let limit: Int
        private var inFlight = 0
        private var peakInFlight = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        init(limit: Int) { self.limit = limit }

        private func acquire() async {
            if inFlight < limit {
                inFlight += 1
                peakInFlight = max(peakInFlight, inFlight)
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        var peakInFlightValue: Int { peakInFlight }
        func resetPeakInFlight() { peakInFlight = 0 }

        private func release() {
            if let next = waiters.first {
                waiters.removeFirst()
                next.resume() // slot handed directly to the next waiter; count unchanged
            } else {
                inFlight -= 1
            }
        }

        func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
            await acquire()
            defer { release() }
            try Task.checkCancellation()
            return try await operation()
        }
    }

    private static let modificationGate = ImageModificationGate(limit: 2)

    /// Test observability for the gate. The peak is maintained by the gate actor,
    /// so it is updated atomically without a second lock in production.
    static func concurrentModificationPeak() async -> Int {
        await modificationGate.peakInFlightValue
    }

    static func resetConcurrentModificationPeak() async {
        await modificationGate.resetPeakInFlight()
    }
    #endif

    /// Runs a Venera `modifyImage(image)` descrambling script against encoded image `data`.
    /// - `environment` supplies the real `appVersion` (default matches `JSRuntimeEnvironment()`);
    ///   production wiring should pass `dependencies.environment` instead of relying on it.
    public static func modifyImage(
        data: Data,
        script: String,
        initScript: String,
        environment: JSRuntimeEnvironment = JSRuntimeEnvironment()
    ) async throws -> Data {
        #if canImport(JavaScriptCore) && canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)
        try Task.checkCancellation()
        return try await modificationGate.run { () async throws -> Data in
            try performModification(
                data: data,
                script: script,
                initScript: initScript,
                environment: environment
            )
        }
        #else
        throw AppError.imageLoadFailed("Image modification is only supported on Apple platforms.")
        #endif
    }

    #if canImport(JavaScriptCore) && canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)
    private static func performModification(
        data: Data,
        script: String,
        initScript: String,
        environment: JSRuntimeEnvironment
    ) throws -> Data {
        try autoreleasepool { () -> Data in
            let inputImage = try PixelImageBuffer.decode(from: data)
            let initialRevision = inputImage.revision
            let store = ImageRegistry(initial: inputImage)
            let vm = JSVirtualMachine()
            guard let context = JSContext(virtualMachine: vm) else {
                throw AppError.jsInitializationFailed("Could not create isolated JSContext for modifyImage")
            }

            let errorBox = LockedErrorBox()
            context.exceptionHandler = { _, exception in
                let exc: JSValue? = exception
                errorBox.set(exc?.toString() ?? "Unknown JS error")
            }

            let bridgeBlock: @convention(block) (JSValue) -> JSValue = { message in
                let currentCtx: JSContext? = JSContext.current()
                let ctx = currentCtx ?? context
                guard message.isObject,
                      let method = message.forProperty("method")?.toString(),
                      method == "image" else {
                    return JSValue(undefinedIn: ctx)
                }
                let fn = message.forProperty("function")?.toString() ?? ""
                do {
                    return try store.handle(function: fn, message: message, context: ctx)
                } catch {
                    ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                    return JSValue(undefinedIn: ctx)
                }
            }

            context.setObject(bridgeBlock, forKeyedSubscript: "sendMessage" as NSString)
            context.setObject(environment.appVersion, forKeyedSubscript: "appVersion" as NSString)

            context.evaluateScript(initScript, withSourceURL: URL(string: "venera://init.js"))
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }

            context.evaluateScript(script, withSourceURL: URL(string: "venera://modifyImage.js"))
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }

            // No `?? 0`: an absent/invalid result is a failure, never "return the
            // untouched input". Only an explicit numeric `result.key` is honoured,
            // and key 0 legitimately denotes the input image itself.
            let runner = """
            (() => {
                let result = modifyImage(new Image(0));
                return (result && typeof result.key === 'number') ? result.key : null;
            })();
            """
            let rawKey = context.evaluateScript(runner)
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }
            guard let rawKey, !rawKey.isUndefined, !rawKey.isNull else {
                throw AppError.imageLoadFailed("modifyImage must return an Image with a numeric key.")
            }
            let keyDouble = rawKey.toDouble()
            // `Int(exactly:)` rejects non-finite, negative, fractional and
            // out-of-range values in one shot. In particular `Double(Int.max)`
            // rounds up to 2^63, so an explicit `<= Double(Int.max)` guard would
            // let 2^63 through and then trap on `Int(keyDouble)`.
            guard let resultKey = Int(exactly: keyDouble) else {
                throw AppError.imageLoadFailed("modifyImage returned an invalid Image key (\(keyDouble)).")
            }
            guard let outputImage = store.image(for: resultKey) else {
                throw AppError.imageLoadFailed("modifyImage returned unknown Image key \(resultKey).")
            }

            // Encode only when pixels actually changed: a new buffer, or an in-place
            // fill on the input image (tracked via `revision`). Otherwise pass the
            // original bytes through, preserving non-PNG inputs.
            let changed = outputImage !== inputImage || outputImage.revision != initialRevision
            return changed ? try outputImage.encodePNG() : data
        }
    }
    #endif

    #if canImport(JavaScriptCore)
    private final class ImageRegistry {
        private var images: [Int: PixelImageBuffer] = [:]
        private var nextKey = 1

        init(initial: PixelImageBuffer) {
            images[0] = initial
        }

        func image(for key: Int) -> PixelImageBuffer? {
            images[key]
        }

        private func insert(_ image: PixelImageBuffer) throws -> Int {
            let (next, overflow) = nextKey.addingReportingOverflow(1)
            guard !overflow else {
                throw AppError.imageLoadFailed("Image registry key space exhausted.")
            }
            let key = nextKey
            nextKey = next
            images[key] = image
            return key
        }

        func handle(function: String, message: JSValue, context: JSContext) throws -> JSValue {
            switch function {
            case "copyRange":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                guard let image = images[key] else { return JSValue(nullIn: context) }
                let x = Int(message.forProperty("x")?.toInt32() ?? 0)
                let y = Int(message.forProperty("y")?.toInt32() ?? 0)
                let w = Int(message.forProperty("width")?.toInt32() ?? 0)
                let h = Int(message.forProperty("height")?.toInt32() ?? 0)
                let created = try image.copyRange(x: x, y: y, width: w, height: h)
                return JSValue(int32: Int32(try insert(created)), in: context)

            case "copyAndRotate90":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                guard let image = images[key] else { return JSValue(nullIn: context) }
                let created = try image.copyAndRotate90()
                return JSValue(int32: Int32(try insert(created)), in: context)

            case "fillImageAt":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                let key2 = Int(message.forProperty("image")?.toInt32() ?? -1)
                guard let target = images[key], let source = images[key2] else {
                    return JSValue(undefinedIn: context)
                }
                let x = Int(message.forProperty("x")?.toInt32() ?? 0)
                let y = Int(message.forProperty("y")?.toInt32() ?? 0)
                try target.fillImageAt(x: x, y: y, source: source)
                return JSValue(undefinedIn: context)

            case "fillImageRangeAt":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                let key2 = Int(message.forProperty("image")?.toInt32() ?? -1)
                guard let target = images[key], let source = images[key2] else {
                    return JSValue(undefinedIn: context)
                }
                let x = Int(message.forProperty("x")?.toInt32() ?? 0)
                let y = Int(message.forProperty("y")?.toInt32() ?? 0)
                let srcX = Int(message.forProperty("srcX")?.toInt32() ?? 0)
                let srcY = Int(message.forProperty("srcY")?.toInt32() ?? 0)
                let w = Int(message.forProperty("width")?.toInt32() ?? 0)
                let h = Int(message.forProperty("height")?.toInt32() ?? 0)
                try target.fillImageRangeAt(x: x, y: y, source: source, srcX: srcX, srcY: srcY, width: w, height: h)
                return JSValue(undefinedIn: context)

            case "getWidth":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                guard let image = images[key] else { return JSValue(nullIn: context) }
                return JSValue(int32: Int32(image.width), in: context)

            case "getHeight":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                guard let image = images[key] else { return JSValue(nullIn: context) }
                return JSValue(int32: Int32(image.height), in: context)

            case "emptyImage":
                let w = Int(message.forProperty("width")?.toInt32() ?? 0)
                let h = Int(message.forProperty("height")?.toInt32() ?? 0)
                let created = try PixelImageBuffer.empty(width: w, height: h)
                return JSValue(int32: Int32(try insert(created)), in: context)

            default:
                return JSValue(undefinedIn: context)
            }
        }
    }
    #endif
}
