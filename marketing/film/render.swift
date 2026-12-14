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
let width = vertical ? 1080 : (preview ? 1920 : 3840)
let height = vertical ? 1920 : (preview ? 1080 : 2160)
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

struct Shot: Decodable {
    let start: Int
    let key: String
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        start = try values.decode(Int.self)
        key = try values.decode(String.self)
    }
}

let data = try Data(contentsOf: URL(fileURLWithPath: "edit.json"))
let cuts = try JSONDecoder().decode([String: [Shot]].self, from: data)
let edit = cuts[vertical ? "social" : "film"]!
let length = vertical ? 30 : 72
let output = FileHandle.standardOutput
let keys = ["land","logo","name","tag","free","url",
            "home","sky","split","inspect","article","permissions",
            "personal","research","signin","transit","bookmark","star",
            "scope","global","key","chat","prompt","copy","pin","favorites",
            "dock","workDock","fly","cursor","example"]
let assets = try keys.map(plate)
for i in 0..<(length * 30) {
    if poster && i != 0 { continue }
    if preview && i % 30 != 15 { continue }
    // Re-camera the portrait cut on the same path, skipping whole passages.
    let index = edit.lastIndex { $0.start <= i / 30 }!
    let shot = edit[index]
    let start = cuts["film"]!.first { $0.key == shot.key }!.start
    let next = index+1 < edit.count ? edit[index+1].start : length
    let stop = next == length ? 72 : cuts["film"]!.first { $0.key == edit[index+1].key }!.start
    let until = ["switch": 22, "spaces": 26, "favorites": 42, "pins": 38,
                 "split": 33, "drift": 7, "end": 70]
    let end = vertical ? until[shot.key] ?? stop : stop
    let phase = Float(i - shot.start * 30) / Float((next-shot.start)*30)
    let t = Float(start) + phase * Float(end-start)
    var params = [poster ? 10.4 : t, Float(width), Float(height), poster ? 1 : 0]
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
