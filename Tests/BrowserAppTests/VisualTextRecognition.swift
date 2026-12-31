// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import ImageIO
import Testing
import Vision
import XCTest

/// Vision OCR for component captures. CI windows render at 1x, where macOS 27 misreads
/// small text, so captures are upscaled before recognition. Bounding boxes stay normalized.
///
/// A synchronous text request blocks its thread until Vision finishes work it schedules on the
/// Swift cooperative pool, which has one thread per CPU. Run on the main actor during a parallel
/// test run, it deadlocked a three-core CI runner whose pool threads were all waiting for the main
/// thread. Requests therefore run one at a time on their own threads, and callers suspend instead of
/// blocking the main actor or a pool thread. A request that hangs in macOS is tried once more on the
/// processor only, without the Neural Engine.
enum VisualTextRecognition {
  /// Seconds for one picture. On hosted Macs a whole test with several pictures, the first ones of
  /// its process, took at most 6 seconds in five runs of December 2026. Ten times that is no slow Mac.
  static let limit: TimeInterval = 60
  private static let work = TimeLimitedWork(
    name: "Reading the text of a picture", otherWay: "on the processor only", limit: limit)

  static func observations(in url: URL, rows: Range<Int>? = nil) async throws
    -> [VNRecognizedTextObservation]
  {
    try await runWithLockedScreenSkip {
      try await work.run { try recognize(upscaledImage(at: url, rows: rows), way: $0) }
    }
  }

  static func lines(in url: URL, rows: Range<Int>? = nil) async throws -> [String] {
    try await observations(in: url, rows: rows).compactMap { $0.topCandidates(1).first?.string }
  }

  /// Reads an in-memory capture as rendered, without upscaling. Language correction stays off so
  /// a word clipped mid-way is not read back as the whole word.
  static func literalLines(in image: CGImage) async throws -> [String] {
    try await runWithLockedScreenSkip {
      try await work.run { try recognize(image, way: $0, usesLanguageCorrection: false) }
        .compactMap { $0.topCandidates(1).first?.string }
    }
  }

  static func recognize(
    _ image: CGImage, way: TimeLimitedWork.Way, usesLanguageCorrection: Bool = true
  ) throws -> [VNRecognizedTextObservation] {
    do {
      return try performRecognition(
        image, processorOnly: way == .other, usesLanguageCorrection: usesLanguageCorrection)
    } catch {
      // Behind a locked screen on local Macs (never CI), the Neural Engine can fail with
      // E5RT error 13. Retry once on the CPU so OCR tests still verify rendered text.
      guard way == .usual,
        ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil,
        isLockedScreenE5RTError(error)
      else { throw error }
      return try performRecognition(
        image, processorOnly: true, usesLanguageCorrection: usesLanguageCorrection)
    }
  }

  static func runWithLockedScreenSkip<T>(
    isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T
  ) async throws -> T {
    do {
      return try await body()
    } catch {
      guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil,
        isLockedScreenE5RTError(error)
      else { throw error }
      let message = "Vision OCR skipped locally: E5RT error 13 behind locked screen"
      if Test.current != nil {
        try Test.cancel(Comment(rawValue: message))
      }
      throw XCTSkip(message)
    }
  }

  private static func performRecognition(
    _ image: CGImage, processorOnly: Bool, usesLanguageCorrection: Bool
  ) throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = usesLanguageCorrection
    if processorOnly { try useProcessorOnly(for: request) }
    try VNImageRequestHandler(cgImage: image).perform([request])
    return request.results ?? []
  }

  private static func isLockedScreenE5RTError(_ error: Error) -> Bool {
    let description = String(describing: error)
    return description.contains("e5rtError")
      && description.contains(
        "e5rt_execution_stream_operation_create_precompiled_compute_operation_with_options")
      && description.contains("13")
  }

  private static func useProcessorOnly(for request: VNRequest) throws {
    for (stage, devices) in try request.supportedComputeStageDevices {
      let processor = devices.first { if case .cpu = $0 { true } else { false } }
      request.setComputeDevice(processor, for: stage)
    }
  }

  private static func upscaledImage(at url: URL, rows: Range<Int>?) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let capture = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw VisualTextRecognitionError.unreadableImage }
    let image: CGImage
    if let rows {
      // CGImage crops use source pixels measured from the top of the saved PNG.
      guard !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= capture.height,
        let band = capture.cropping(
          to: CGRect(x: 0, y: rows.lowerBound, width: capture.width, height: rows.count))
      else { throw VisualTextRecognitionError.invalidTextBand }
      image = band
    } else {
      image = capture
    }
    let scale = rows == nil ? 2 : 4
    guard
      let context = CGContext(
        data: nil, width: image.width * scale, height: image.height * scale,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw VisualTextRecognitionError.unreadableImage }
    context.interpolationQuality = .high
    context.draw(
      image, in: CGRect(x: 0, y: 0, width: image.width * scale, height: image.height * scale))
    guard let upscaled = context.makeImage() else {
      throw VisualTextRecognitionError.unreadableImage
    }
    return upscaled
  }
}

enum VisualTextRecognitionError: Error {
  case unreadableImage, invalidTextBand
}
