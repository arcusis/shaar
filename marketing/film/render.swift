// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Metal

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let kernel = try device.makeLibrary(source: String(contentsOfFile: "scene.metal", encoding: .utf8),
                                    options: nil).makeFunction(name: "frame")!
let pipeline = try device.makeComputePipelineState(function: kernel)
let vertical = CommandLine.arguments.contains("social")
let poster = CommandLine.arguments.contains("poster")
let preview = CommandLine.arguments.contains("preview")
let width = vertical ? 1080 : 1920
let height = vertical ? 1920 : 1080
let buffer = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
var textures = [String: MTLTexture]()

func plate(_ key: String) throws -> MTLTexture {
    if let texture = textures[key] { return texture }
    let data = try Data(contentsOf: URL(fileURLWithPath: "output/cache/\(key).raw"))
    let texture = data.withUnsafeBytes { bytes -> MTLTexture in
        let size = bytes.bindMemory(to: UInt32.self)
        let w = Int(size[0]), h = Int(size[1])
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                        width: w, height: h, mipmapped: false)
        d.storageMode = .shared
        let texture = device.makeTexture(descriptor: d)!
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: bytes.baseAddress! + 8, bytesPerRow: w * 4)
        return texture
    }
    textures[key] = texture
    return texture
}

// Cut points in seconds. Negative IDs are landscape and brand lockups.
let edit = vertical
    ? [(0,-1),(5,0),(9,1),(13,2),(16,3),(19,5),(22,6),(26,-2),(30,-3)]
    : [(0,-1),(9,-2),(12,0),(18,1),(24,2),(30,7),(32,3),(35,4),(39,5),(45,6),(53,-2),(60,-3)]
let objects = [["profiles","color"],["search","search"],["tools","profiles"],
               ["controls","controls"],["private","private"],["rtl","ltr"],["pip","pip"],["logo","logo"]]
let output = FileHandle.standardOutput
for i in 0..<(edit.last!.0 * 30) {
    if poster && i != 0 { continue }
    if preview && i % 30 != 0 { continue }
    let t = Float(i) / 30
    let index = edit.lastIndex { Float($0.0) <= t }!
    let (start, id) = edit[index]
    let duration = edit[index+1].0 - start
    var params = [t, t - Float(start), Float(duration), poster ? -4 : Float(id), Float(width), Float(height)]
    var keys = ["land","logo","name","tag","free","url"]
    if id >= 0 {
        keys += objects[id] + ["label\(id)", "title\(id)", "detail\(id)"]
    } else {
        keys += Array(repeating: "logo", count: 5)
    }
    let assets = try keys.map(plate)
    try autoreleasepool {
        let command = queue.makeCommandBuffer()!
        let encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBytes(&params, length: params.count * 4, index: 1)
        for (n, texture) in assets.enumerated() { encoder.setTexture(texture, index: n) }
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        try output.write(contentsOf: Data(bytesNoCopy: buffer.contents(), count: buffer.length, deallocator: .none))
    }
}
