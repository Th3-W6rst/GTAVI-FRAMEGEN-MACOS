// Drawing with Metal and upscaling with MetalFX.

import AppKit
import Metal
import MetalFX

/// Draws each frame with Metal and upscales it with MetalFX to the display's real size.
final class Renderer {
    let layer = CAMetalLayer()
    var isUpscalingEnabled = true
    /// 1 leaves the image as it came; lower values brighten the shadows.
    var shadowExponent: Float = 1
    private(set) var summary = "Waiting for video"

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let conversionPipeline: MTLRenderPipelineState
    private let copyPipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    private var scaler: MTLFXSpatialScaler?
    private var scalerInput: MTLTexture?
    private var scalerOutput: MTLTexture?
    private var fittedVideoSize = CGSize(width: 1920, height: 1080)

    // Converts the capture card's image (separate luma and chroma, BT.709) to red, green and blue.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex fullScreenVertex(uint index [[vertex_id]]) {
        float2 p = float2((index << 1) & 2, index & 2);
        Vertex out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }
    fragment float4 convertYCbCr(Vertex in [[stage_in]], texture2d<float> luma [[texture(0)]], texture2d<float> chroma [[texture(1)]], constant float &shadowExponent [[buffer(0)]]) {
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        float y = (luma.sample(linearSampler, in.uv).r - 16.0 / 255.0) * (255.0 / 219.0);
        float2 c = (chroma.sample(linearSampler, in.uv).rg - 128.0 / 255.0) * (255.0 / 224.0);
        float3 rgb = float3(y + 1.5748 * c.y, y - 0.1873 * c.x - 0.4681 * c.y, y + 1.8556 * c.x);
        // An exponent below 1 brightens the dark parts without blowing out the bright ones.
        return float4(pow(saturate(rgb), float3(shadowExponent)), 1.0);
    }
    // Copies the already upscaled image to the drawable, pixel for pixel.
    fragment float4 copyImage(Vertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        constexpr sampler nearestSampler(filter::nearest, address::clamp_to_edge);
        return image.sample(nearestSampler, in.uv);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Renderer.shaderSource, options: nil)
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fullScreenVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "convertYCbCr")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let conversionPipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        descriptor.fragmentFunction = library.makeFunction(name: "copyImage")
        guard let copyPipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.commandQueue = commandQueue
        self.conversionPipeline = conversionPipeline
        self.copyPipeline = copyPipeline
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = true
        // Console games are made for an ordinary display (sRGB). Tagging the layer as BT.709 video makes macOS
        // darken the shadows too much: a level of 14 out of 255 became 3 and vanished into black.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    private func texture(of frame: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> CVMetalTexture? {
        guard let textureCache else { return nil }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, frame, nil, format,
            CVPixelBufferGetWidthOfPlane(frame, plane), CVPixelBufferGetHeightOfPlane(frame, plane), plane, &texture)
        return texture
    }

    private func prepareScaler(inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) -> Bool {
        if let scaler, scaler.inputWidth == inputWidth, scaler.inputHeight == inputHeight,
           scaler.outputWidth == outputWidth, scaler.outputHeight == outputHeight,
           scalerInput != nil, scalerOutput != nil { return true }
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = inputWidth
        descriptor.inputHeight = inputHeight
        descriptor.outputWidth = outputWidth
        descriptor.outputHeight = outputHeight
        descriptor.colorTextureFormat = .bgra8Unorm
        descriptor.outputTextureFormat = .bgra8Unorm
        descriptor.colorProcessingMode = .perceptual
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device),
              let newScaler = descriptor.makeSpatialScaler(device: device) else { scaler = nil; return false }
        let small = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: inputWidth, height: inputHeight, mipmapped: false)
        small.usage = newScaler.colorTextureUsage.union([.renderTarget, .shaderRead])
        small.storageMode = .private
        let large = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: outputWidth, height: outputHeight, mipmapped: false)
        large.usage = newScaler.outputTextureUsage.union(.shaderRead)
        large.storageMode = .private
        scalerInput = device.makeTexture(descriptor: small)
        scalerOutput = device.makeTexture(descriptor: large)
        scaler = newScaler
        return scalerInput != nil && scalerOutput != nil
    }

    /// Positions the image in the window. Always call from the main thread; `area` is the available space, in points.
    func fit(in area: CGRect, scale: CGFloat, videoSize: CGSize? = nil) {
        if let videoSize { fittedVideoSize = videoSize }
        guard area.width > 0, area.height > 0, fittedVideoSize.height > 0 else { return }
        // The image takes the largest rectangle possible without distortion; the rest stays black.
        let aspectRatio = fittedVideoSize.width / fittedVideoSize.height
        var target = area
        if area.width / area.height > aspectRatio {
            target.size.width = (area.height * aspectRatio).rounded()
            target.origin.x = ((area.width - target.width) / 2).rounded()
        } else {
            target.size.height = (area.width / aspectRatio).rounded()
            target.origin.y = ((area.height - target.height) / 2).rounded()
        }
        let drawableSize = CGSize(width: (target.width * scale).rounded(), height: (target.height * scale).rounded())
        if layer.frame != target || layer.drawableSize != drawableSize {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.frame = target
            layer.drawableSize = drawableSize
            CATransaction.commit()
        }
    }

    /// Called by the draw thread, once per display refresh.
    /// `onPresented` receives the time the image actually appeared on screen, to measure latency.
    func draw(_ frame: CVPixelBuffer, to drawable: CAMetalDrawable, onPresented: ((CFTimeInterval) -> Void)? = nil) {
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let outputWidth = drawable.texture.width, outputHeight = drawable.texture.height
        guard width > 0, height > 0 else { return }

        guard let luma = texture(of: frame, plane: 0, format: .r8Unorm),
              let chroma = texture(of: frame, plane: 1, format: .rg8Unorm),
              let lumaTexture = CVMetalTextureGetTexture(luma), let chromaTexture = CVMetalTextureGetTexture(chroma),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else { return }

        // MetalFX only kicks in when the display has more pixels than the image; otherwise there is nothing to upscale.
        let upscale = isUpscalingEnabled && outputWidth > width && outputHeight > height
            && prepareScaler(inputWidth: width, inputHeight: height, outputWidth: outputWidth, outputHeight: outputHeight)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = upscale ? scalerInput : drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(conversionPipeline)
        encoder.setFragmentTexture(lumaTexture, index: 0)
        encoder.setFragmentTexture(chromaTexture, index: 1)
        var exponent = shadowExponent
        encoder.setFragmentBytes(&exponent, length: MemoryLayout<Float>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        if upscale, let scaler, let scalerOutput {
            scaler.colorTexture = scalerInput
            scaler.outputTexture = scalerOutput
            scaler.encode(commandBuffer: commandBuffer)
            // The upscaled image reaches the drawable through a render pass, not a direct blit: a blit would
            // need a drawable opened for reading and writing, which is not the system default.
            let finalPass = MTLRenderPassDescriptor()
            finalPass.colorAttachments[0].texture = drawable.texture
            finalPass.colorAttachments[0].loadAction = .dontCare
            finalPass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: finalPass) {
                encoder.setRenderPipelineState(copyPipeline)
                encoder.setFragmentTexture(scalerOutput, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }
        }
        summary = upscale
            ? "\(width)x\(height) upscaled to \(outputWidth)x\(outputHeight) with MetalFX"
            : "\(width)x\(height) stretched to \(outputWidth)x\(outputHeight), no MetalFX"

        if let onPresented { drawable.addPresentedHandler { presented in onPresented(presented.presentedTime) } }
        commandBuffer.present(drawable)
        // Keeps the frame and textures alive until the GPU is done with them.
        commandBuffer.addCompletedHandler { _ in _ = (frame, luma, chroma) }
        commandBuffer.commit()
    }
}
