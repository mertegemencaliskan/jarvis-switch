import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "✔ \(name)" : "✘ \(name)")
    if !ok { failures += 1 }
}
func approx(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }
func tempDir() -> String {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).path
    try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}
func write(_ data: Data, _ path: String) { try! data.write(to: URL(fileURLWithPath: path)) }

extension FixedWidthInteger {
    fileprivate var littleEndianBytes: [UInt8] {
        var b = [UInt8](repeating: 0, count: MemoryLayout<Self>.size)
        withUnsafeBytes(of: littleEndian) { b = [UInt8]($0) }
        return b
    }
}

struct TensorSpec { let name: String; let dims: [UInt64]; let type: UInt32 }

func makeGGUF(version: UInt32 = 3,
              meta: [(key: String, type: UInt32, value: [UInt8])] = [],
              tensors: [TensorSpec]) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { d.append(contentsOf: v.littleEndianBytes) }
    func u64(_ v: UInt64) { d.append(contentsOf: v.littleEndianBytes) }
    func str(_ s: String) { u64(UInt64(s.utf8.count)); d.append(contentsOf: s.utf8) }
    d.append(contentsOf: "GGUF".utf8)
    u32(version)
    if version == 1 { u32(UInt32(tensors.count)); u32(UInt32(meta.count)) }
    else { u64(UInt64(tensors.count)); u64(UInt64(meta.count)) }
    for (key, type, bytes) in meta { str(key); u32(type); d.append(contentsOf: bytes) }
    for t in tensors {
        str(t.name); u32(UInt32(t.dims.count))
        for dim in t.dims { u64(dim) }
        u32(t.type); u64(0)
    }
    return d
}

func writeTemp(_ data: Data, _ name: String = "model.gguf") -> String {
    let p = tempDir() + "/" + name
    write(data, p)
    return p
}
