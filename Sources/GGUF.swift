import Foundation

/// Lightweight GGUF binary header reader.
///
/// Reads only the header and tensor-info table of a `.gguf` shard: magic, version, tensor count,
/// metadata key/values (skipped), and each tensor's `(name, dims, ggml_type, offset)`. Tensor data
/// is never read, so a 15 GB shard costs the same as a tiny one. This is the GGUF counterpart of
/// `safetensorsHeader`: quantization is measured from the file itself, so new quant naming schemes
/// (`UD-Q4_K_XL`, `MXFP4`, `TQ2_0`, ...) can never make the app claim a model is unquantized again.

/// One ggml tensor type: how many elements one block holds and how many bytes that block takes.
struct GGUFTypeInfo {
    let name: String
    let blockElements: UInt64
    let blockBytes: UInt64
    var bitsPerWeight: Double { Double(blockBytes * 8) / Double(blockElements) }
}

enum GGUFType {
    /// ggml_type enum IDs (llama.cpp `ggml.h`). Unknown IDs return nil and are excluded from averages
    /// instead of being guessed.
    static func info(_ id: UInt32) -> GGUFTypeInfo? {
        switch id {
        case 0: return GGUFTypeInfo(name: "F32", blockElements: 1, blockBytes: 4)
        case 1: return GGUFTypeInfo(name: "F16", blockElements: 1, blockBytes: 2)
        case 2: return GGUFTypeInfo(name: "Q4_0", blockElements: 32, blockBytes: 18)
        case 3: return GGUFTypeInfo(name: "Q4_1", blockElements: 32, blockBytes: 20)
        case 6: return GGUFTypeInfo(name: "Q5_0", blockElements: 32, blockBytes: 22)
        case 7: return GGUFTypeInfo(name: "Q5_1", blockElements: 32, blockBytes: 24)
        case 8: return GGUFTypeInfo(name: "Q8_0", blockElements: 32, blockBytes: 34)
        case 9: return GGUFTypeInfo(name: "Q8_1", blockElements: 32, blockBytes: 36)
        case 10: return GGUFTypeInfo(name: "Q2_K", blockElements: 256, blockBytes: 84)
        case 11: return GGUFTypeInfo(name: "Q3_K", blockElements: 256, blockBytes: 110)
        case 12: return GGUFTypeInfo(name: "Q4_K", blockElements: 256, blockBytes: 144)
        case 13: return GGUFTypeInfo(name: "Q5_K", blockElements: 256, blockBytes: 176)
        case 14: return GGUFTypeInfo(name: "Q6_K", blockElements: 256, blockBytes: 210)
        case 15: return GGUFTypeInfo(name: "Q8_K", blockElements: 256, blockBytes: 292)
        case 16: return GGUFTypeInfo(name: "IQ2_XXS", blockElements: 256, blockBytes: 66)
        case 17: return GGUFTypeInfo(name: "IQ2_XS", blockElements: 256, blockBytes: 74)
        case 18: return GGUFTypeInfo(name: "IQ3_XXS", blockElements: 256, blockBytes: 98)
        case 19: return GGUFTypeInfo(name: "IQ1_S", blockElements: 256, blockBytes: 50)
        case 20: return GGUFTypeInfo(name: "IQ4_NL", blockElements: 32, blockBytes: 18)
        case 21: return GGUFTypeInfo(name: "IQ3_S", blockElements: 256, blockBytes: 110)
        case 22: return GGUFTypeInfo(name: "IQ2_S", blockElements: 256, blockBytes: 82)
        case 23: return GGUFTypeInfo(name: "IQ4_XS", blockElements: 256, blockBytes: 136)
        case 24: return GGUFTypeInfo(name: "I8", blockElements: 1, blockBytes: 1)
        case 25: return GGUFTypeInfo(name: "I16", blockElements: 1, blockBytes: 2)
        case 26: return GGUFTypeInfo(name: "I32", blockElements: 1, blockBytes: 4)
        case 27: return GGUFTypeInfo(name: "I64", blockElements: 1, blockBytes: 8)
        case 28: return GGUFTypeInfo(name: "F64", blockElements: 1, blockBytes: 8)
        case 29: return GGUFTypeInfo(name: "IQ1_M", blockElements: 256, blockBytes: 56)
        case 30: return GGUFTypeInfo(name: "BF16", blockElements: 1, blockBytes: 2)
        case 34: return GGUFTypeInfo(name: "TQ1_0", blockElements: 256, blockBytes: 54)
        case 35: return GGUFTypeInfo(name: "TQ2_0", blockElements: 256, blockBytes: 66)
        case 39: return GGUFTypeInfo(name: "MXFP4", blockElements: 32, blockBytes: 17)
        case 40: return GGUFTypeInfo(name: "NVFP4", blockElements: 64, blockBytes: 36)
        default: return nil
        }
    }
}

/// Parameter-weighted quantization summary over one or more main GGUF shards.
struct GGUFQuantStats {
    var averageBits: Double          // parameter-weighted bits per weight over recognized tensors
    var totalElements: UInt64        // elements in recognized tensors
    var version: UInt32
    var tensorCount: Int             // all tensor infos seen (including unrecognized types)
    var breakdown: [(name: String, share: Double, bits: Double)]  // largest type first, share of recognized elements
}

/// Sequential little-endian reader over a file, for header-sized reads only.
private final class GGUFReader {
    private let fh: FileHandle
    init(_ fh: FileHandle) { self.fh = fh }

    func readExact(_ n: Int) -> Data? {
        guard n >= 0 else { return nil }
        var out = Data()
        out.reserveCapacity(n)
        while out.count < n {
            guard let chunk = try? fh.read(upToCount: n - out.count), !chunk.isEmpty else { return nil }
            out.append(chunk)
        }
        return out
    }

    private func littleEndian<T: FixedWidthInteger>(_ n: Int, _ make: ([UInt8]) -> T) -> T? {
        guard let d = readExact(n), d.count == n else { return nil }
        return make([UInt8](d))
    }

    func u32() -> UInt32? {
        littleEndian(4) { b in UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24 }
    }
    func u64() -> UInt64? {
        littleEndian(8) { b in (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[$1]) << (8 * UInt64($1)) } }
    }
    func string() -> String? {
        guard let len = u64(), len <= 1_000_000 else { return nil }
        guard let d = readExact(Int(len)) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Skip one metadata value of the given GGUF metadata value type.
    func skipValue(type: UInt32) -> Bool {
        switch type {
        case 0, 1, 7: return readExact(1) != nil          // UINT8, INT8, BOOL
        case 2, 3: return readExact(2) != nil             // UINT16, INT16
        case 4, 5, 6: return readExact(4) != nil          // UINT32, INT32, FLOAT32
        case 10, 11, 12: return readExact(8) != nil       // UINT64, INT64, FLOAT64
        case 8: return string() != nil                    // STRING
        case 9:                                            // ARRAY
            guard let elem = u32(), elem != 9, let count = u64(), count <= 10_000_000 else { return false }
            for _ in 0..<count where !skipValue(type: elem) { return false }
            return true
        default: return false
        }
    }
}

/// Parse the header and tensor-info table of one `.gguf` shard. Nil on bad magic, unsupported
/// version, truncation, or a shard with no recognized tensor types.
func parseGGUF(path: String) -> GGUFQuantStats? {
    guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? fh.close() }
    let r = GGUFReader(fh)
    guard let magic = r.readExact(4), magic == Data("GGUF".utf8) else { return nil }
    guard let version = r.u32(), (1...3).contains(version) else { return nil }
    func count() -> UInt64? { version == 1 ? r.u32().map { UInt64($0) } : r.u64() }
    guard let tensorCount = count(), let metaCount = count(), tensorCount < 1_000_000, metaCount < 1_000_000 else { return nil }
    for _ in 0..<metaCount {
        guard r.string() != nil, let t = r.u32(), r.skipValue(type: t) else { return nil }
    }
    var weightedBits = 0.0, knownElements: UInt64 = 0, seen = 0
    var byType: [String: (elements: UInt64, bits: Double)] = [:]
    for _ in 0..<tensorCount {
        guard r.string() != nil, let nDims = r.u32(), nDims <= 8 else { return nil }
        var elements: UInt64 = 1
        for _ in 0..<nDims {
            guard let d = r.u64() else { return nil }
            let (product, overflow) = elements.multipliedReportingOverflow(by: d)
            guard !overflow else { return nil }
            elements = product
        }
        guard let typeId = r.u32(), r.u64() != nil else { return nil }
        seen += 1
        guard let info = GGUFType.info(typeId) else { continue }
        weightedBits += info.bitsPerWeight * Double(elements)
        guard elements > 0, elements <= (1 << 53) - knownElements else { return nil }
        knownElements += elements
        if var entry = byType[info.name] {
            entry.elements += elements; byType[info.name] = entry
        } else {
            byType[info.name] = (elements, info.bitsPerWeight)
        }
    }
    guard knownElements > 0 else { return nil }
    let breakdown = byType.map { (name: $0.key, share: Double($0.value.elements) / Double(knownElements), bits: $0.value.bits) }
        .sorted { $0.share > $1.share }
    return GGUFQuantStats(averageBits: weightedBits / Double(knownElements),
                          totalElements: knownElements, version: version, tensorCount: seen, breakdown: breakdown)
}

/// Merge per-shard stats into one parameter-weighted summary.
func combinedGGUFStats(_ parts: [GGUFQuantStats]) -> GGUFQuantStats? {
    guard !parts.isEmpty else { return nil }
    var weighted = 0.0, total: UInt64 = 0, tensors = 0, version: UInt32 = 0
    var byType: [String: (elements: UInt64, bits: Double)] = [:]
    for p in parts {
        weighted += p.averageBits * Double(p.totalElements)
        guard p.totalElements <= (1 << 53) - total else { return nil }
        total += p.totalElements; tensors += p.tensorCount
        version = max(version, p.version)
        for b in p.breakdown {
            let elems = UInt64((b.share * Double(p.totalElements)).rounded())
            if var entry = byType[b.name] { entry.elements += elems; byType[b.name] = entry }
            else { byType[b.name] = (elems, b.bits) }
        }
    }
    guard total > 0 else { return nil }
    let breakdown = byType.map { (name: $0.key, share: Double($0.value.elements) / Double(total), bits: $0.value.bits) }
        .sorted { $0.share > $1.share }
    return GGUFQuantStats(averageBits: weighted / Double(total), totalElements: total,
                          version: version, tensorCount: tensors, breakdown: breakdown)
}

/// Main model shards in a directory: every `.gguf` except vision projectors (`mmproj*`) and
/// draft models, sorted for determinism.
func mainGGUFFiles(in dir: String) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return names.filter { name in
        let lower = name.lowercased()
        return lower.hasSuffix(".gguf") && !lower.hasPrefix("mmproj") && !lower.contains("draft")
    }.sorted().map { dir + "/" + $0 }
}
