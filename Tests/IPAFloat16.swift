// Let the device Swift compiler construct the native enum and Hasher.
// The small wrappers in IPAFloat16.c force out-of-line standard library calls.
@_silgen_name("ipaHalfRound")
private func rounded(_ rule: FloatingPointRoundingRule, _ h: Float16) -> Float16
@_silgen_name("ipaHalfCombine")
private func combine(_ hasher: inout Hasher, _ h: Float16)
@_silgen_name("ipaHalfSeeded")
private func seeded(_ seed: Int, _ h: Float16) -> Int
@_silgen_name("ipaHalfHash")
private func hashHalf(_ h: Float16) -> Int

@_silgen_name("ipaHalfHelpers")
public func checkHalfHelpers(_ bits: UInt16) -> Int {
    let x = Float16(bitPattern: bits)
    let normalized: UInt16 = bits == 0x8000 ? 0 : bits
    var a = Hasher(), b = Hasher()
    combine(&a, x)
    b.combine(normalized)
    if a.finalize() != b.finalize() { return 1 }
    if seeded(71, x) != normalized._rawHashValue(seed: 71) { return 2 }
    if hashHalf(x) != normalized.hashValue { return 3 }
    if rounded(.toNearestOrEven, x).bitPattern != x.rounded(.toNearestOrEven).bitPattern { return 4 }
    if rounded(.up, x).bitPattern != x.rounded(.up).bitPattern { return 5 }
    if rounded(.down, x).bitPattern != x.rounded(.down).bitPattern { return 6 }
    return 0
}
