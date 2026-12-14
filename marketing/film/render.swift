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
let length = vertical ? 30 : 60
let specials = ["dawn": -5, "gate": -1, "brand": -2, "return": -6, "end": -3]
let details = ["profiles", "search", "choice", "permissions", "warning", "incognito", "protection"]
let output = FileHandle.standardOutput
for i in 0..<(length * 30) {
    if poster && i != 0 { continue }
    if preview && i % 30 != 15 { continue }
    let index = edit.lastIndex { $0.start <= i / 30 }!
    let shot = edit[index]
    let key = shot.key
    let next = index+1 < edit.count ? edit[index+1].start : length
    let elapsed = i - shot.start * 30
    let movie = key == "player" || key == "cinema"
    let layout = movie ? (key == "player" ? 2 : 3) : (details.contains(key) ? 1 : 0)
    let id = poster ? -4 : specials[key] ?? layout
    var params = [Float(i)/30, Float(elapsed)/30, Float(next-shot.start), Float(id),
                  Float(width), Float(height), Float(index % 2), key == "profiles" ? 1 : 0]
    var keys = ["land","logo","name","tag","free","url"]
    if id >= 0 {
        let frame = "pip-\(elapsed + (key == "cinema" ? 90 : 0))"
        let plateKey = key == "query4" ? "step\(min(4, elapsed/12 + 1))" : key
        keys += [movie ? frame : plateKey, movie ? "controls" : "logo", key+"Label", key+"Title"]
    } else {
        keys += Array(repeating: "logo", count: 4)
    }
    let assets = try keys.map(plate)
    if movie { textures.removeValue(forKey: keys[6]) }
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
