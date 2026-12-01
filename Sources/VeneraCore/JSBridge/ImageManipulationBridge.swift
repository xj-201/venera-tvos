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

    public init(width: Int, height: Int, bytes: [UInt8]) throws {
        guard width > 0, height > 0 else {
            throw AppError.imageLoadFailed("Image dimensions must be positive (\(width)x\(height)).")
        }
        guard bytes.count == width * height * 4 else {
            throw AppError.imageLoadFailed("Pixel buffer length mismatch.")
        }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public static func empty(width: Int, height: Int) throws -> PixelImageBuffer {
        try PixelImageBuffer(width: width, height: height, bytes: [UInt8](repeating: 0, count: width * height * 4))
    }

    public func copyRange(x: Int, y: Int, width: Int, height: Int) throws -> PixelImageBuffer {
        guard x >= 0, y >= 0, width > 0, height > 0,
              x + width <= self.width, y + height <= self.height else {
            throw AppError.imageLoadFailed(
                "copyRange out of bounds: (\(x), \(y), \(width), \(height)) on \(self.width)x\(self.height)"
            )
        }
        var result = [UInt8](repeating: 0, count: width * height * 4)
        let srcStride = self.width * 4
        let dstStride = width * 4
        for row in 0..<height {
            let srcStart = (y + row) * srcStride + x * 4
            let dstStart = row * dstStride
            result.replaceSubrange(dstStart..<(dstStart + dstStride), with: bytes[srcStart..<(srcStart + dstStride)])
        }
        return try PixelImageBuffer(width: width, height: height, bytes: result)
    }

    public func copyAndRotate90() throws -> PixelImageBuffer {
        var result = [UInt8](repeating: 0, count: width * height * 4)
        let newWidth = height
        for row in 0..<height {
            for col in 0..<width {
                let srcOffset = (row * width + col) * 4
                let dstCol = height - row - 1
                let dstRow = col
                let dstOffset = (dstRow * newWidth + dstCol) * 4
                result[dstOffset] = bytes[srcOffset]
                result[dstOffset + 1] = bytes[srcOffset + 1]
                result[dstOffset + 2] = bytes[srcOffset + 2]
                result[dstOffset + 3] = bytes[srcOffset + 3]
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
        guard x >= 0, y >= 0, srcX >= 0, srcY >= 0, width >= 0, height >= 0,
              x + width <= self.width, y + height <= self.height,
              srcX + width <= source.width, srcY + height <= source.height else {
            throw AppError.imageLoadFailed("fillImageRangeAt out of bounds.")
        }
        if width == 0 || height == 0 { return }
        let dstStride = self.width * 4
        let srcStride = source.width * 4
        let copyBytes = width * 4
        for row in 0..<height {
            let dstStart = (y + row) * dstStride + x * 4
            let srcStart = (srcY + row) * srcStride + srcX * 4
            bytes.replaceSubrange(
                dstStart..<(dstStart + copyBytes),
                with: source.bytes[srcStart..<(srcStart + copyBytes)]
            )
        }
    }

    #if canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)
    public static func decode(from data: Data) throws -> PixelImageBuffer {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw AppError.imageLoadFailed("Unable to decode image data.")
        }
        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = rgba.withUnsafeMutableBytes({ ptr in
            CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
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
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let dataCopy = Data(bytes)
        guard let provider = CGDataProvider(data: dataCopy as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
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
    #endif

    /// Runs a Venera `modifyImage(image)` descrambling script against encoded image `data`, returning PNG bytes.
    public static func modifyImage(
        data: Data,
        script: String,
        initScript: String
    ) async throws -> Data {
        #if canImport(JavaScriptCore) && canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)
        return try await Task.detached(priority: .userInitiated) {
            let inputImage = try PixelImageBuffer.decode(from: data)
            let store = ImageRegistry(initial: inputImage)
            let vm = JSVirtualMachine()
            let contextBox: JSContext? = JSContext(virtualMachine: vm)
            guard let context = contextBox else {
                throw AppError.jsInitializationFailed("Could not create isolated JSContext for modifyImage")
            }

            let errorBox = LockedErrorBox()
            context.exceptionHandler = { _, exc in
                let excBox: JSValue? = exc
                errorBox.set(excBox?.toString() ?? "Unknown JS error")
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
            context.setObject("1.6.0", forKeyedSubscript: "appVersion" as NSString)

            context.evaluateScript(initScript, withSourceURL: URL(string: "venera://init.js"))
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }

            context.evaluateScript(script, withSourceURL: URL(string: "venera://modifyImage.js"))
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }

            let runner = """
            (() => {
                let img = new Image(0);
                let result = modifyImage(img);
                return result && typeof result.key === 'number' ? result.key : 0;
            })();
            """
            let resultKeyVal = context.evaluateScript(runner)
            if let err = errorBox.take() {
                throw AppError.jsException(err)
            }
            let resultKey = Int(resultKeyVal?.toInt32() ?? 0)
            guard let outputImage = store.image(for: resultKey) else {
                throw AppError.imageLoadFailed("modifyImage returned invalid Image key \(resultKey)")
            }
            return try outputImage.encodePNG()
        }.value
        #else
        throw AppError.imageLoadFailed("Image modification is only supported on Apple platforms.")
        #endif
    }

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

        private func insert(_ image: PixelImageBuffer) -> Int {
            let key = nextKey
            nextKey += 1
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
                return JSValue(int32: Int32(insert(created)), in: context)

            case "copyAndRotate90":
                let key = Int(message.forProperty("key")?.toInt32() ?? -1)
                guard let image = images[key] else { return JSValue(nullIn: context) }
                let created = try image.copyAndRotate90()
                return JSValue(int32: Int32(insert(created)), in: context)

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
                return JSValue(int32: Int32(insert(created)), in: context)

            default:
                return JSValue(undefinedIn: context)
            }
        }
    }
    #endif
}
