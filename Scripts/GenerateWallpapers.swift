// Run from the Liquid Engine directory. Generated assets are bundled, no Metal
// compilation or shader animation is needed on users' machines.
import AppKit
import Metal
import AVFoundation

let width = 1920
let height = 1080
let frames = 240
let args = CommandLine.arguments
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let shader = try String(contentsOfFile: "Scripts/Wallpapers.metal", encoding: .utf8)
let library = try device.makeLibrary(source: shader, options: nil)
var cache: CVMetalTextureCache!
CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
let directory = URL(fileURLWithPath: "Resources", isDirectory: true)
let context = CIContext(mtlDevice: device)
let color = CGColorSpace(name: CGColorSpace.sRGB)!

func render(_ name: String) throws {
    let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: name)!)
    let target = directory.appendingPathComponent(name + ".mp4")
    let previewOnly = args.contains("--preview")
    let output = directory.appendingPathComponent(name + ".tmp.mp4")
    try? FileManager.default.removeItem(at: output)
    let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000,
            AVVideoMaxKeyFrameIntervalKey: 120, AVVideoExpectedSourceFrameRateKey: 24],
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    ]
    let input = AVAssetWriterInput(mediaType:.video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,
        sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime:.zero)
    for frame in 0..<(previewOnly ? 1 : frames) {
        try autoreleasepool {
            while !input.isReadyForMoreMediaData {
                if let error = writer.error { throw error }
                usleep(1000)
            }
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer) == 0)
            var texture: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil,cache,buffer!,nil,.bgra8Unorm,width,height,0,&texture)
            let command = queue.makeCommandBuffer()!
            let encoder = command.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(CVMetalTextureGetTexture(texture!)!,index:0)
            var t = Float(frame) * 2 * .pi / Float(frames)
            encoder.setBytes(&t, length:4, index:0)
            encoder.dispatchThreads(.init(width:width,height:height,depth:1),
                                    threadsPerThreadgroup:.init(width:16,height:16,depth:1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            if frame == 0 {
                let ci = CIImage(cvPixelBuffer:buffer!,options:[.colorSpace:color])
                try context.writeJPEGRepresentation(of:ci, to: directory.appendingPathComponent(name + ".jpg"), colorSpace:color)
            }
            guard adaptor.append(buffer!,withPresentationTime:CMTime(value:Int64(frame),timescale:24)) else {
                throw writer.error ?? NSError(domain: "AVWriter", code:1)
            }
        }
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value:0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error! }
    if previewOnly { try FileManager.default.removeItem(at: output) } else {
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: output, to: target)
    }
    print("Rendered", name)
}
let scenes = ["aurora", "dusk", "tide", "orbit"]
for scene in scenes where args.contains(scene) || !scenes.contains(where: { args.contains($0) }) {
    try render(scene)
}
