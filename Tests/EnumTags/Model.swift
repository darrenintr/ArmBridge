public enum Position<T: Hashable> {
    case row(id: T, offset: Double)
    case bottom
}

@inline(never) public func make<T: Hashable>(_ id: T, _ mode: Int) -> Position<T>? {
    if mode == 0 { return nil }
    if mode == 1 { return .bottom }
    return .row(id: id, offset: 4.0)
}

@inline(never) public func outer<T: Hashable>(_ id: T, _ mode: Int) -> Position<T>?? {
    if mode == 3 { return nil }
    return .some(make(id, mode))
}

@inline(never) public func tag<T>(_ value: T?) -> Bool { value == nil }
