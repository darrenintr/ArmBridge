// A mixed workload for the Swift library and Observation callback masks.
// Check values with deterministic operations; Swift's process hash seed varies.
import Foundation
import Observation

@Observable
final class Model {
    var value = "sample"
    var edits = 0
    @ObservationIgnored var changes = 0
}

@inline(never)
func exercise(_ model: Model, _ iterations: Int) -> Int {
    var checks = 0
    var observers = 0
    for i in 0..<iterations {
        let value = (i & 1 == 0) ? "plain text" : "編輯長文字，也測試非 ASCII 內容。"
        if i % 128 == 0 {
            withObservationTracking {
                _ = model.edits
            } onChange: {
                model.notify()
            }
            observers += 1
        }
        model.value = value
        model.edits += 1
        let current = model.value
        let ns = current as NSString
        let erased = ns as Any
        guard let copy = erased as? String else { fatalError("unable to bridge NSString") }
        let a = AnyHashable(current)
        let b = AnyHashable(copy)
        precondition(a == b && a.hashValue == b.hashValue)
        checks += current.utf8.count
    }
    precondition(model.edits == iterations && model.changes == observers)
    return checks
}

extension Model {
    func notify() { changes += 1 }
}

let loops = 4000
_ = exercise(Model(), 40)
let start = DispatchTime.now().uptimeNanoseconds
let check = exercise(Model(), loops)
let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1000
precondition(check == loops / 2 * ("plain text".utf8.count + "編輯長文字，也測試非 ASCII 內容。".utf8.count))
print("PASS: Swift observed values, string bridging and hashing checksum=\(check) us=\(elapsed)")

// Exercise key-path patterns with arguments supplied by the caller. Keep
// this correctness check outside the timed observation workload.
@inline(never)
func element<Value>(_ index: Int, _: Value.Type) -> WritableKeyPath<[Value], Value> {
    return \[Value].[index]
}

var words = ["alpha", "beta", "gamma"]
for index in words.indices {
    let path = element(index, String.self)
    precondition(words[keyPath: path] == words[index])
    words[keyPath: path] = "item-\(index)"
}
precondition(words == ["item-0", "item-1", "item-2"])
print("PASS: generic writable key paths with captured indices")
