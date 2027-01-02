// Native implementations of Swift entry points absent from Intel overlays.
// Loaded only when a guest imports one of those entry points, not by libhao's
// ordinary startup. Swift manages generic buffer callbacks and Array ownership.
import Accelerate
import Foundation

// getVaList is out of line. Native Swift builds a SysV register-save
// header, but arm64 consumers expect consecutive argument words. Retain
// the backing store until the caller's autorelease pool drains.
@_silgen_name("hao_swift_get_va_list")
public func guestVaList(_ arguments: [CVarArg]) -> UnsafeMutableRawPointer {
    let storage = NSMutableData()
    for argument in arguments {
        argument._cVarArgEncoding.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { storage.append(base, length: bytes.count) }
        }
    }
    if storage.length == 0 { storage.length = MemoryLayout<Int>.stride }
    let pointer = storage.mutableBytes
    _ = Unmanaged.passRetained(storage).autorelease()
    return pointer
}

// The original entry point constrains U.Element to Float16. Intel Swift cannot
// name that type, but its guest metadata has the binary16 layout installed by
// swift.c. Keep U generic: callers may supply any AccelerateBuffer conformance.
@_silgen_name("hao_swift_float16_to_float")
public func float16ToFloat<U: AccelerateBuffer>(_ source: U) -> [Float] {
    Array<Float>(unsafeUninitializedCapacity: source.count) { output, initialized in
        convertPlanes(source, to: &output, narrowing: false)
        initialized = output.count
    }
}

// The host's Float16 declaration has no fields. Keep array allocation
// generic so Swift reads the device value witnesses registered in swift.c
// and returns real Array<Float16> storage, including its element metadata.
@inline(never)
private func halfArray<Element, Source: AccelerateBuffer>(
    _: Element.Type, source: Source
) -> [Element] where Source.Element == Float {
    precondition(MemoryLayout<Element>.stride == 2)
    return Array<Element>(unsafeUninitializedCapacity: source.count) { output, initialized in
        convertPlanes(source, to: &output, narrowing: true)
        initialized = output.count
    }
}

// Ask Swift for the same mangled type metadata the guest uses.
private let halfMetadata: Any.Type = _typeByName("s7Float16V")!

@_silgen_name("hao_swift_float_to_float16")
public func floatToFloat16<U: AccelerateBuffer>(_ source: U) -> AnyObject where U.Element == Float {
    func allocate<Element>(_ type: Element.Type) -> AnyObject {
        // Swift Array and the returned owned storage reference both occupy
        // one word. Avoid an Objective-C NSArray bridge or a UInt16 array.
        unsafeBitCast(halfArray(type, source: source), to: AnyObject.self)
    }
    return _openExistential(halfMetadata, do: allocate)
}

private func convertPlanes<S: AccelerateBuffer, D: AccelerateMutableBuffer>(
    _ source: S, to destination: inout D, narrowing: Bool
) {
    let count = source.count
    let from = MemoryLayout<S.Element>.stride, to = MemoryLayout<D.Element>.stride
    precondition(from == (narrowing ? 4 : 2) && to == (narrowing ? 2 : 4))
    precondition(count == destination.count)
    if count == 0 { return }
    source.withUnsafeBufferPointer { input in
        destination.withUnsafeMutableBufferPointer { output in
            precondition(input.count == count && output.count == count)
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress!),
                                    height: 1, width: UInt(count), rowBytes: count * from)
            var dst = vImage_Buffer(data: UnsafeMutableRawPointer(output.baseAddress!),
                                    height: 1, width: UInt(count), rowBytes: count * to)
            let flags = vImage_Flags(kvImageNoFlags)
            let result = narrowing ? vImageConvert_PlanarFtoPlanar16F(&src, &dst, flags)
                                   : vImageConvert_Planar16FtoPlanarF(&src, &dst, flags)
            precondition(result == kvImageNoError)
        }
    }
}

@_silgen_name("hao_swift_store_float16")
public func storeHalf<S: AccelerateBuffer, D: AccelerateMutableBuffer>(_ source: S, _ destination: inout D)
    where S.Element == Float {
    convertPlanes(source, to: &destination, narrowing: true)
}

@_silgen_name("hao_swift_store_float")
public func storeFloat<S: AccelerateBuffer, D: AccelerateMutableBuffer>(_ source: S, _ destination: inout D)
    where D.Element == Float {
    convertPlanes(source, to: &destination, narrowing: false)
}
