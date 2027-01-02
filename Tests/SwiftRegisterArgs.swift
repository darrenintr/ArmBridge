@_silgen_name("scan_mixed_args")
private func scanMixedArgs(_ first: UnsafeRawPointer, _ last: UnsafeRawPointer, _ selfWord: UnsafeRawPointer) -> Int32

@_silgen_name("scan_one_arg")
private func scanOneArg(_ object: UnsafeRawPointer, _ register: Int) -> Int32

@_silgen_name("scan_swift_word")
private func scanSwiftWord(_ text: String, _ scalar: Int, _ fourth: UnsafeRawPointer, _ selfWord: UnsafeRawPointer) -> Int

private final class ClosureBox {
    var transform: (Int) -> Int

    @inline(never)
    init(_ n: Int) {
        transform = { x in x &+ n }
    }

    @inline(never)
    func reset(_ n: Int) {
        transform = { x in x &- n }
    }
}

@inline(never)
private func address(_ value: ClosureBox) -> UnsafeRawPointer {
    UnsafeRawPointer(Unmanaged.passUnretained(value).toOpaque())
}

@inline(never)
private func exerciseMixed(_ n: Int) {
    let a = ClosureBox(n), b = ClosureBox(n + 1), c = ClosureBox(n + 2)
    precondition(scanMixedArgs(address(a), address(b), address(c)) > 0)
    precondition(a.transform(100) == 100 + n)
    precondition(b.transform(200) == 201 + n)
    precondition(c.transform(300) == 302 + n)
    a.reset(n)
    b.reset(n + 1)
    c.reset(n + 2)
    precondition(scanMixedArgs(address(a), address(b), address(c)) > 0)
    precondition(a.transform(100) == 100 - n)
    precondition(b.transform(200) == 199 - n)
    precondition(c.transform(300) == 298 - n)
}

@inline(never)
private func exerciseSwiftWord(_ n: Int) {
    let a = ClosureBox(n), b = ClosureBox(n + 1)
    precondition(scanSwiftWord("你🙂", n, address(a), address(b)) == 2)
    precondition(a.transform(100) == 100 + n && b.transform(200) == 201 + n)
    a.reset(n)
    b.reset(n + 1)
    precondition(scanSwiftWord("abc", n, address(a), address(b)) == 3)
    precondition(a.transform(100) == 100 - n && b.transform(200) == 199 - n)
}

@inline(never)
private func exerciseOne(_ register: Int, _ n: Int) {
    let box = ClosureBox(n)
    precondition(scanOneArg(address(box), register) > 0)
    precondition(box.transform(100) == 100 + n)
    box.reset(n)
    precondition(scanOneArg(address(box), register) > 0)
    precondition(box.transform(100) == 100 - n)
}

for i in 1...100 {
    exerciseMixed(i)
    exerciseSwiftWord(i)
    for register in 0...7 { exerciseOne(register, i) }
    exerciseOne(20, i)
}
print("PASS: Swift closure object arguments in x0-x7 and x20 across scalar words and mutation")
