// Local ActivityKit ABI for iPhoneOS guests in the Catalyst host.
// Records live in this process only. No WidgetKit surface, system Live
// Activity, notification, push token or publisher identity is created.
import Foundation

public protocol ActivityAttributes: Codable {
    associatedtype ContentState: Codable & Hashable
}

public struct ActivityContent<State: Codable & Hashable>: CustomStringConvertible {
    public var description: String {
        "ActivityContent(state: \(state), staleDate: \(String(describing: staleDate)), relevanceScore: \(relevanceScore))"
    }

    public let state: State
    public let staleDate: Date?
    public let relevanceScore: Double

    public init(state: State, staleDate: Date?, relevanceScore: Double = 0) {
        self.state = state
        self.staleDate = staleDate
        self.relevanceScore = relevanceScore
    }
}

public enum ActivityState: Codable, Hashable, Sendable {
    case pending, active, ended, dismissed, stale
}

public enum ActivityStyle: Hashable { case standard, transient }

public struct ActivityUIDismissalPolicy: Equatable, Sendable {
    fileprivate let deadline: Date?
    public static let `default` = Self(deadline: nil)
    public static let immediate = Self(deadline: .distantPast)
    public static func after(_ date: Date) -> Self { Self(deadline: date) }
}

public struct PushType: Equatable {
    private let channelName: String?
    public static var token: Self { Self(channelName: nil) }
    public static func channel(_ name: String) -> Self { Self(channelName: name) }
}

public enum ActivityAuthorizationError: LocalizedError, CustomNSError, Hashable {
    case unsupported, unsupportedTarget
    public static var errorDomain: String { "dev.local.ArmBridge.LocalActivities" }
    public var errorCode: Int { self == .unsupported ? 1 : 2 }
    public var failureReason: String? {
        self == .unsupported ? "Remote updates require a device." : "Live Activities are not enabled by this app."
    }
}

// Each iterator owns its subscription. The source holds only weak references,
// so breaking out of a for-await loop releases even a never-ending stream.
// Serialize deliveries outside the registry lock: releasing an old payload
// can run arbitrary guest deinitializers.
private let delivery = DispatchQueue(label: "dev.local.ArmBridge.activity-events")

private final class Subscription<Value> {
    private var iterator: AsyncStream<Value>.Iterator
    let output: AsyncStream<Value>.Continuation

    init() {
        let pair = AsyncStream<Value>.makeStream()
        iterator = pair.stream.makeAsyncIterator()
        output = pair.continuation
    }
    func next() async -> Value? { await iterator.next() }
    deinit { output.finish() }
}

private final class Events<Value> {
    private let listeners = NSHashTable<Subscription<Value>>.weakObjects()
    private var closed = false

    deinit { finish() }

    func subscribe() -> Subscription<Value> {
        let listener = Subscription<Value>()
        Registry.shared.modify { _ in
            if closed { listener.output.finish() }
            else { listeners.add(listener) }
        }
        return listener
    }

    // Producers call these methods under the same lock as the state change.
    func send(_ value: Value) {
        let outputs = listeners.allObjects.map(\.output)
        if outputs.isEmpty { return }
        delivery.async { for output in outputs { output.yield(value) } }
    }

    func finish() {
        closed = true
        let outputs = listeners.allObjects.map(\.output)
        listeners.removeAllObjects()
        delivery.async { for output in outputs { output.finish() } }
    }
}

public final class ActivityAuthorizationInfo {
    public init() {}
    public var areActivitiesEnabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true
    }
    public var frequentPushesEnabled: Bool { false }
}

// A non-generic store lets Activity<Attributes>.activities find other
// requests of the same specialization after their caller drops its handle.
private final class Registry: @unchecked Sendable {
    static let shared = Registry()
    private let lock = NSLock()
    private var channels: [ObjectIdentifier: AnyObject] = [:]

    func requests<T>(for type: T.Type) -> Events<T> {
        modify { _ in
            let key = ObjectIdentifier(type)
            if let existing = channels[key] as? Events<T> { return existing }
            let events = Events<T>()
            channels[key] = events
            return events
        }
    }

    private var entries: [String: AnyObject] = [:]

    func modify<T>(_ body: (inout [String: AnyObject]) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&entries)
    }
}

// Non-final methods deliberately export resilient Swift dispatch thunks.
// The SDK has both contentState (16.1) and ActivityContent (16.2+) callers.
public class Activity<Attributes: ActivityAttributes>: Identifiable {
    public typealias ContentState = Attributes.ContentState
    public let id: String
    public let attributes: Attributes
    private let states = Events<ActivityState>()
    private let updates = Events<ActivityContent<ContentState>>()
    private let legacyUpdates = Events<ContentState>()
    private var expiration: DispatchWorkItem?
    private var revision: UInt64 = 0
    private var latest: ActivityContent<ContentState>
    private var dismissal: ActivityUIDismissalPolicy?

    private init(_ attributes: Attributes, _ content: ActivityContent<ContentState>) {
        id = UUID().uuidString
        self.attributes = attributes
        latest = content
    }

    public static func request(attributes: Attributes, contentState: ContentState,
                               pushType: PushType? = nil) throws -> Activity {
        try request(attributes: attributes, content: .init(state: contentState, staleDate: nil), pushType: pushType)
    }

    public static func request(attributes: Attributes, content: ActivityContent<ContentState>,
                               pushType: PushType? = nil) throws -> Activity {
        try request(attributes: attributes, content: content, pushType: pushType, style: .standard)
    }

    public static func request(attributes: Attributes, content: ActivityContent<ContentState>,
                               pushType: PushType? = nil, style: ActivityStyle) throws -> Activity {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw ActivityAuthorizationError.unsupportedTarget }
        guard pushType == nil else { throw ActivityAuthorizationError.unsupported }
        let activity = Activity(attributes, content)
        let requests = Registry.shared.requests(for: Activity.self)
        Registry.shared.modify {
            $0[activity.id] = activity
            requests.send(activity)
            activity.scheduleExpiration()
        }
        return activity
    }

    public static var activities: [Activity] {
        let snapshot = Registry.shared.modify { Array($0.values) }
        return snapshot.compactMap { $0 as? Activity }
    }

    public var activityState: ActivityState {
        Registry.shared.modify { _ in currentState }
    }

    private var currentState: ActivityState {
        if let dismissal {
            if let deadline = dismissal.deadline, deadline <= Date() { return .dismissed }
            return .ended
        }
        if let date = latest.staleDate, date <= Date() { return .stale }
        return .active
    }

    // Both content replacement and dismissal can supersede an earlier timer.
    private func scheduleExpiration() {
        expiration?.cancel()
        expiration = nil
        revision &+= 1
        let stamp = revision
        let expected: ActivityState = dismissal == nil ? .stale : .dismissed
        let date = dismissal == nil ? latest.staleDate : dismissal?.deadline
        guard let date, date > Date(), date != .distantFuture else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Registry.shared.modify { _ in
                guard self.revision == stamp else { return }
                if self.currentState != expected {
                    self.scheduleExpiration()
                    return
                }
                self.states.send(expected)
                if expected == .dismissed { self.states.finish() }
            }
        }
        expiration = task
        delivery.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow), execute: task)
    }

    public static var activityUpdates: ActivityUpdates { .init(source: Registry.shared.requests(for: Activity.self)) }
    public struct ActivityUpdates: AsyncSequence {
        public typealias Element = Activity<Attributes>
        fileprivate let source: Events<Element>
        public func makeAsyncIterator() -> Iterator { .init(subscription: source.subscribe()) }
        public struct Iterator: AsyncIteratorProtocol {
            fileprivate let subscription: Subscription<Element>
            public func next() async -> Element? { await subscription.next() }
        }
    }

    public var activityStateUpdates: ActivityStateUpdates { .init(source: states) }
    public struct ActivityStateUpdates: AsyncSequence {
        public typealias Element = ActivityState
        fileprivate let source: Events<Element>
        public func makeAsyncIterator() -> Iterator { .init(subscription: source.subscribe()) }
        public struct Iterator: AsyncIteratorProtocol {
            fileprivate let subscription: Subscription<Element>
            public func next() async -> Element? { await subscription.next() }
        }
    }

    public var contentUpdates: ContentUpdates { .init(source: updates) }
    public struct ContentUpdates: AsyncSequence {
        public typealias Element = ActivityContent<ContentState>
        fileprivate let source: Events<Element>
        public func makeAsyncIterator() -> Iterator { .init(subscription: source.subscribe()) }
        public struct Iterator: AsyncIteratorProtocol {
            fileprivate let subscription: Subscription<Element>
            public func next() async -> Element? { await subscription.next() }
        }
    }

    public var contentStateUpdates: ContentStateUpdates { .init(source: legacyUpdates) }
    public struct ContentStateUpdates: AsyncSequence {
        public typealias Element = ContentState
        fileprivate let source: Events<Element>
        public func makeAsyncIterator() -> Iterator { .init(subscription: source.subscribe()) }
        public struct Iterator: AsyncIteratorProtocol {
            fileprivate let subscription: Subscription<Element>
            public func next() async -> Element? { await subscription.next() }
        }
    }

    public var content: ActivityContent<ContentState> { Registry.shared.modify { _ in latest } }
    public var contentState: ContentState { content.state }
    public var pushToken: Data? { nil }
    public static var pushToStartToken: Data? { nil }

    private func apply(_ newValue: ActivityContent<ContentState>?, ending: ActivityUIDismissalPolicy?) {
        // Retire the old value outside the lock. Its fields can own guest
        // objects whose deinitializers in turn query the activity registry.
        let previous = Registry.shared.modify { entries -> ActivityContent<ContentState>? in
            guard dismissal == nil else { return nil }
            let old = latest
            let previousState = currentState
            if let newValue {
                latest = newValue
                updates.send(newValue)
                legacyUpdates.send(newValue.state)
            }
            if let ending {
                dismissal = ending
                entries.removeValue(forKey: id)
                updates.finish()
                legacyUpdates.finish()
            }
            let nextState = currentState
            if nextState != previousState { states.send(nextState) }
            scheduleExpiration()
            if ending != nil && expiration == nil { states.finish() }
            return old
        }
        withExtendedLifetime(previous) {}
    }

    public func update(using contentState: ContentState) async {
        apply(.init(state: contentState, staleDate: nil), ending: nil)
    }

    public func update(_ content: ActivityContent<ContentState>) async {
        apply(content, ending: nil)
    }

    public func end(using contentState: ContentState? = nil, dismissalPolicy: ActivityUIDismissalPolicy = .default) async {
        apply(contentState.map { .init(state: $0, staleDate: nil) }, ending: dismissalPolicy)
    }

    public func end(_ content: ActivityContent<ContentState>?, dismissalPolicy: ActivityUIDismissalPolicy = .default) async {
        apply(content, ending: dismissalPolicy)
    }
}
