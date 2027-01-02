@_silgen_name("arc_retain")
private func retain(_ object: UnsafeRawPointer) -> UnsafeRawPointer

@_silgen_name("arc_release")
private func release(_ object: UnsafeRawPointer)

@_silgen_name("arc_bridge_retain")
private func bridgeRetain(_ bits: UInt) -> UInt

@_silgen_name("arc_bridge_release")
private func bridgeRelease(_ bits: UInt)

@_silgen_name("array_copy")
private func arrayCopy(_ dest: UnsafeMutableRawPointer, _ src: UnsafeRawPointer, _ count: Int, _ type: Any.Type)

@_silgen_name("array_destroy")
private func arrayDestroy(_ dest: UnsafeMutableRawPointer, _ count: Int, _ type: Any.Type)

// The native array runtime calls the static value witnesses. Keep the
// destination alive across the return so a missed retain is observable.
private struct One { let value: String }
private struct Keyed { let key: Int; let value: String }
private struct Pair { let left, right: String }
private struct Record { let key: Int; let left, right: String }
private final class Token {
    let count: UnsafeMutablePointer<Int>
    init(_ count: UnsafeMutablePointer<Int>) { self.count = count }
    deinit { count.pointee += 1 }
}
private struct Owner { let key: Int; let value: String; let number: Int; let tokens: [Token] }
private struct Strong { let key: Int; let token: Token } // swift_retain, not a BridgeObject

@inline(never)
private func copied<T>(_ input: T) -> UnsafeMutablePointer<T> {
    let result = UnsafeMutablePointer<T>.allocate(capacity: 1)
    withUnsafePointer(to: input) { arrayCopy(result, $0, 1, T.self) }
    return result
}

@inline(never)
private func discard<T>(_ value: UnsafeMutablePointer<T>) {
    arrayDestroy(value, 1, T.self)
    value.deallocate()
}

private func exerciseValues(_ count: UnsafeMutablePointer<Int>) {
    for i in 1...32 {
        let left = String(repeating: "漢字", count: i)
        let right = "another string with an independent allocation \(i)"
        let one = copied(One(value: left))
        let keyed = copied(Keyed(key: i, value: right))
        let pair = copied(Pair(left: left, right: right))
        let record = copied(Record(key: i, left: right, right: left))
        precondition(one.pointee.value == left && keyed.pointee.key == i && keyed.pointee.value == right)
        precondition(pair.pointee.left == left && pair.pointee.right == right)
        precondition(record.pointee.key == i && record.pointee.left == right && record.pointee.right == left)
        discard(one); discard(keyed); discard(pair); discard(record)
        let owner = copied(Owner(key: i, value: right, number: i + 1, tokens: [Token(count)]))
        let strong = copied(Strong(key: i, token: Token(count)))
        precondition(owner.pointee.tokens[0].count == count && strong.pointee.token.count == count)
        precondition(count.pointee == (i - 1) * 2)
        discard(owner)
        precondition(count.pointee == i * 2 - 1)
        discard(strong)
        precondition(count.pointee == i * 2)
    }
}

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

var destroyed = 0
withUnsafeMutablePointer(to: &destroyed) { exerciseValues($0) }
precondition(destroyed == 64)
print("PASS: Swift value witnesses copy live fields and release owned elements once")

var counter = 0
withUnsafeMutablePointer(to: &counter) { address in
    for delta in 1...12 {
        exercise(delta, address)
    }
}
precondition(counter == 234)
print("PASS: Swift retain/release preserve closure deinit and BridgeObject spare bits")
