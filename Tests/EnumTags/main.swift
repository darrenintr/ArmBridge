// Keep the generic writers in a separate compilation unit. Specializing them
// to String in this file would skip the native single-payload witnesses.
@inline(never) func exercise(_ text: String) {
    for n in [0, 1, 2] {
        let value = make(text, n)
        precondition((value == nil) == (n == 0))
        precondition(tag(value) == (n == 0))
        switch (n, value) {
        case (0, .none), (1, .some(.bottom)): break
        case let (2, .some(.row(id, x))): precondition(id == text && x == 4)
        default: fatalError("incorrect payload or tag")
        }
    }
    for n in [3, 0, 1, 2] {
        let value = outer(text, n)
        precondition((value == nil) == (n == 3))
        precondition(tag(value) == (n == 3))
        switch (n, value) {
        case (3, .none), (0, .some(.none)), (1, .some(.some(.bottom))): break
        case let (2, .some(.some(.row(id, x)))): precondition(id == text && x == 4)
        default: fatalError("incorrect nested payload or tag")
        }
    }
}
exercise("")
exercise("中文")
exercise(String(repeating: "abc", count: 24))
print("PASS: generic String enum tags, nested Optional and live payloads")
