import Darwin

private protocol Provider {
    associatedtype Payload
}
private struct TextProvider: Provider {
    typealias Payload = String
}
private enum Outcome<P: Provider> {
    case value(P.Payload)
    case empty
}

private typealias Classifier = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32

private func check<T>(_ value: T, _ classify: Classifier) -> Int32 {
    let metadata = unsafeBitCast(T.self, to: UnsafeRawPointer.self)
    return withUnsafePointer(to: value) { classify(metadata, UnsafeRawPointer($0)) }
}

private func run() {
    guard CommandLine.arguments.count == 2,
          let library = dlopen(CommandLine.arguments[1], RTLD_NOW | RTLD_LOCAL),
          let function = dlsym(library, "hao_sv_common_leaf_value") else {
        fatalError("could not load the Swift leaf classifier")
    }
    let classify = unsafeBitCast(function, to: Classifier.self)
    guard check(Optional<Int>.some(7), classify) == 1 else {
        fatalError("scalar Optional control was not certified")
    }
    let value = Outcome<TextProvider>.value("synthetic")
    guard check(value, classify) == 0 else {
        fatalError("generic enum incorrectly certified")
    }
    print("PASS: generic enum with an associated-type payload was declined")
}

run()
