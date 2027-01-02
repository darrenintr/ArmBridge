// Compile without whole-module optimization to exercise the exported
// generic vDSP overloads rather than an inlined implementation.
import Accelerate
import Foundation

@inline(never)
func checkConversion(_ source: [Float], expected: [UInt16]) {
    let half = vDSP.floatToFloat16(source)
    precondition(half.count == source.count)
    precondition(half.map { $0.bitPattern } == expected)
    // Copy-on-write and append must use the actual Float16 value witnesses.
    var copy = half
    copy.append(Float16(bitPattern: 0x3c00))
    copy[0] = Float16(bitPattern: 0x4000)
    precondition(copy.count == half.count + 1 && copy[0].bitPattern == 0x4000)
    precondition(half.map { $0.bitPattern } == expected)
    var result = [Float](repeating: 42, count: half.count)
    vDSP.convertElements(of: half, to: &result)
    precondition(result.map { $0.bitPattern } == source.map { $0.bitPattern })
    let back = vDSP.float16ToFloat(half)
    precondition(back.map { $0.bitPattern } == result.map { $0.bitPattern })
    var destination = [Float16](repeating: 9, count: source.count + 2)
    destination.withUnsafeMutableBufferPointer { buffer in
        var inner = UnsafeMutableBufferPointer(rebasing: buffer[1..<(buffer.count - 1)])
        vDSP.convertElements(of: source, to: &inner)
    }
    precondition(destination[0].bitPattern == 0x4880)
    precondition(destination[destination.count-1].bitPattern == 0x4880)
    precondition(destination.dropFirst().dropLast().map { $0.bitPattern } == expected)
}

@main
struct AccelerateTest {
    static func main() {
        checkConversion([0, -0.0, 1.5, -2, 65504, 0x1p-24, .infinity],
                        expected: [0, 0x8000, 0x3e00, 0xc000, 0x7bff, 1, 0x7c00])
        checkConversion([], expected: [])
        FileHandle.standardError.write(Data("PASS: Accelerate binary16 array and mutable buffer conversions\n".utf8))
    }
}
