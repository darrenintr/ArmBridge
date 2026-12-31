import Darwin

// The enum uses the first sixteen bytes. The nested Optional reference
// supplies spare values for the surrounding Optional tuple.
private enum Frame { case one(Int), two(UInt64), three(UInt32) }
private final class Ref {
    let serial: Int
    init(_ serial: Int) { self.serial = serial }
    deinit { print("release \(serial)") }
}
private struct Promise { let ref: Ref }
private typealias Row = (Frame, Promise?)?

@inline(never) private func verify(_ buffer: UnsafeBufferPointer<Row>, _ serial: Int) {
    precondition(buffer.count > 3 && MemoryLayout<Row>.stride == 24)
    precondition(buffer[0] == nil && buffer[buffer.count - 1] == nil)
    guard case .some((.one(1), nil)) = buffer[1],
          case .some((.two(2), .some(let promise))) = buffer[2],
          promise.ref.serial == serial else { fatalError("live value corrupted") }
    print("verified \(serial)")
    fflush(nil)
}
@inline(never) private func fill(_ buffer: inout UnsafeMutableBufferPointer<Row>, _ serial: Int) {
    buffer[1] = (.one(1), nil)
    buffer[2] = (.two(2), Promise(ref: Ref(serial)))
    verify(UnsafeBufferPointer(buffer), serial)
}
@inline(never) private func exercise(_ n: Int) {
    var repeated = [Row](repeating: nil, count: n)
    repeated.withUnsafeMutableBufferPointer { fill(&$0, 1) }
    var contiguous = ContiguousArray<Row>(repeating: nil, count: n)
    contiguous.withUnsafeMutableBufferPointer { fill(&$0, 2) }
    let a = [Row](unsafeUninitializedCapacity: n) { p, count in
        p.initialize(repeating: nil)
        count = n
        fill(&p, 3)
    }
    let b = ContiguousArray<Row>(unsafeUninitializedCapacity: n) { p, count in
        p.initialize(repeating: nil)
        count = n
        fill(&p, 4)
    }
    precondition(a.count == n && b.count == n)
    var copy = repeated
    copy[0] = (.three(0), nil)
    precondition(copy[0] != nil && repeated[0] == nil)
    precondition(Array<Row>(repeating: nil, count: n - n).isEmpty)
}
exercise(7 + CommandLine.arguments.count)
print("PASS: Swift array allocation, Optional tuples, copy-on-write and final release")
