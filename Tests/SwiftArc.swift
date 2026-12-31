@_silgen_name("arc_retain")
private func retain(_ object: UnsafeRawPointer) -> UnsafeRawPointer

@_silgen_name("arc_release")
private func release(_ object: UnsafeRawPointer)

@_silgen_name("arc_bridge_retain")
private func bridgeRetain(_ bits: UInt) -> UInt

@_silgen_name("arc_bridge_release")
private func bridgeRelease(_ bits: UInt)

private final class ClosureBox {
    let transform: (Int) -> Int
    let counter: UnsafeMutablePointer<Int>

    init(_ delta: Int, _ counter: UnsafeMutablePointer<Int>) {
        transform = { $0 + delta }
        self.counter = counter
    }

    deinit {
        counter.pointee = transform(counter.pointee)
    }
}

@inline(never)
private func make(_ delta: Int, _ counter: UnsafeMutablePointer<Int>) -> UnsafeRawPointer {
    UnsafeRawPointer(Unmanaged.passRetained(ClosureBox(delta, counter)).toOpaque())
}

private func exercise(_ delta: Int, _ counter: UnsafeMutablePointer<Int>) {
    let before = counter.pointee
    let object = make(delta, counter)
    precondition(retain(object) == object)
    release(object)
    precondition(counter.pointee == before)
    release(object)
    precondition(counter.pointee == before + delta)

    let bridgedObject = make(2 * delta, counter)
    // Bit 1 is spare in native Swift object pointers on macOS arm64 and x86_64.
    let bits = UInt(bitPattern: bridgedObject) | 2
    precondition(bridgeRetain(bits) == bits)
    bridgeRelease(bits)
    precondition(counter.pointee == before + delta)
    bridgeRelease(bits)
    precondition(counter.pointee == before + 3 * delta)
}

var counter = 0
withUnsafeMutablePointer(to: &counter) { address in
    for delta in 1...12 {
        exercise(delta, address)
    }
}
precondition(counter == 234)
print("PASS: Swift retain/release preserve closure deinit and BridgeObject spare bits")
