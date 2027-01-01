// Exercise the native value walker directly. Only mutate a borrowed copy of
// the bytes, never create or destroy a Swift value with a reserved tag.
final class Link {}
enum Storage { case text(String), link(Link) }
struct Row {
    var storage: Storage
    var limit: Int?
}

let type = unsafeBitCast(Row.self, to: UnsafeRawPointer.self)
let storage = unsafeBitCast(Storage.self, to: UnsafeRawPointer.self)
let limit = unsafeBitCast(Int?.self, to: UnsafeRawPointer.self)
precondition(hao_sv_common_string_reference_layout(storage) == 1)
precondition(hao_sv_common_string_reference_layout(limit) == 0)
let storageTag = MemoryLayout<Row>.offset(of: \.storage)! + MemoryLayout<Storage>.size - 1
let limitTag = MemoryLayout<Row>.offset(of: \.limit)! + MemoryLayout<Int>.size
var bytes = [UInt8](repeating: 0, count: MemoryLayout<Row>.size)

func check(_ rejected: UnsafeRawPointer? = nil, inactive: Bool = false) {
    var patch = empty_patch(), passes: UInt32 = 0
    var unresolved: UnsafeRawPointer?
    let count = bytes.withUnsafeBytes {
        hao_sv_collect_value_patches(type, $0.baseAddress, &patch, 1, &unresolved,
                                     1 | Int32(HAO_SV_SOURCE_GUEST), nil, &passes)
    }
    precondition(unresolved == rejected)
    if rejected != nil {
        precondition(count == -1 && passes == HAO_SV_KNOWN_WRONG)
    } else {
        let expected = HAO_SV_PASS_IDENTICAL | (inactive ? HAO_SV_PASS_INACTIVE : 0)
        precondition(count == 0 && passes == expected)
    }
}

// Warm the same plan, flip both tags in place and verify that a failed
// inspection never poisons the following visit to the same storage.
for value in [Storage.text("A long string for the row"), .link(Link())] {
    for number in [3, nil, 9] {
        let row = Row(storage: value, limit: number)
        withUnsafeBytes(of: row) { source in
            bytes.withUnsafeMutableBytes { $0.copyMemory(from: source) }
            check(inactive: number == nil)
            for reserved in [UInt8(2), 255] {
                bytes[storageTag] = reserved
                check(storage)
                bytes[storageTag] = source[storageTag]
                bytes[limitTag] = reserved
                check(limit)
                bytes[limitTag] = source[limitTag]
                check(inactive: number == nil)
            }
        }
    }
}
print("PASS: Swift value walks rechecked String/reference and Optional tags, including reserved bytes")
