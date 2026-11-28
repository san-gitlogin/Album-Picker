// Counts faces and people in each photo with Apple's Vision framework. Read-only.
// usage: swift people.swift <list of image paths file> <out.csv>
import Foundation
import ImageIO
import Vision

let paths = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n").map(String.init)
var rows = [String](repeating: "", count: paths.count)
let lock = NSLock()
DispatchQueue.concurrentPerform(iterations: paths.count) { i in
    let url = URL(fileURLWithPath: paths[i])
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { return }
    let faces = VNDetectFaceRectanglesRequest()
    let humans = VNDetectHumanRectanglesRequest()
    humans.upperBodyOnly = false
    let h = VNImageRequestHandler(cgImage: img, options: [:])
    try? h.perform([faces, humans])
    let f = faces.results ?? []
    let p = humans.results ?? []
    // Size of the biggest face/person relative to the frame: portraits are close-ups.
    let bigFace = f.map { $0.boundingBox.height }.max() ?? 0
    let bigPerson = p.map { $0.boundingBox.height * $0.boundingBox.width }.max() ?? 0
    let line = "\(paths[i]),\(f.count),\(p.count),\(String(format: "%.3f", bigFace)),\(String(format: "%.3f", bigPerson))"
    lock.lock(); rows[i] = line; lock.unlock()
}
try! ("path,faces,people,bigFace,bigPerson\n" + rows.joined(separator: "\n") + "\n").write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
