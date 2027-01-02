// Compile against the actual iPhoneOS SDK, independently of the host
// module. No widget, device authorization, timer UI or network is needed.
import ActivityKit
import Foundation

struct Parcel: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var step: Int
        var name: String
    }
    var reference: String
}

struct Other: ActivityAttributes {
    typealias ContentState = Int
}

@main
struct ActivityTest {
    static func main() async throws {
        alarm(20)
        let auth = ActivityAuthorizationInfo()
        let declared = Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true
        precondition(auth.areActivitiesEnabled == declared && !auth.frequentPushesEnabled)
        let parcel = Parcel(reference: "alpha")
        let initial = ActivityContent(state: Parcel.ContentState(step: 1, name: "ready"), staleDate: nil)
        if !declared {
            do {
                _ = try Activity.request(attributes: parcel, content: initial)
                fatalError("undeclared activity was accepted")
            } catch ActivityAuthorizationError.unsupportedTarget {}
            FileHandle.standardError.write(Data("PASS: undeclared local activity rejected\n".utf8))
            return
        }
        let requests = Activity<Parcel>.activityUpdates.makeAsyncIterator()
        let active = try Activity.request(attributes: parcel, content: initial)
        let received = await requests.next()
        precondition(received?.id == active.id)
        let contents = active.contentUpdates.makeAsyncIterator()
        let states = active.activityStateUpdates.makeAsyncIterator()
        precondition(active.attributes.reference == parcel.reference && active.activityState == .active)
        precondition(active.content.state == initial.state && active.pushToken == nil)
        precondition(Activity<Parcel>.activities.map(\.id) == [active.id] && Activity<Other>.activities.isEmpty)
        // Exercise the 16.1 dispatch thunks alongside a different active
        // specialization. These must not share state or an identifier.
        let legacy = try Activity.request(attributes: Other(), contentState: 41)
        let oldStyle = legacy.contentStateUpdates.makeAsyncIterator()
        await legacy.update(using: 42)
        let newStep = await oldStyle.next()
        precondition(newStep == 42)
        precondition(legacy.contentState == 42 && legacy.id != active.id)
        await legacy.end(using: nil, dismissalPolicy: .immediate)
        precondition(Activity<Other>.activities.isEmpty && Activity<Parcel>.activities.count == 1)
        let next = Parcel.ContentState(step: 2, name: "shipped")
        await active.update(ActivityContent(state: next, staleDate: .distantPast, relevanceScore: 10))
        precondition(active.activityState == .stale && active.content.state == next && active.content.relevanceScore == 10)
        let stale = await states.next()
        let changed = await contents.next()
        precondition(stale == .stale && changed?.state == next && changed?.relevanceScore == 10)
        let last = Parcel.ContentState(step: 3, name: "arrived")
        await active.end(ActivityContent(state: last, staleDate: nil), dismissalPolicy: .immediate)
        let final = await contents.next()
        let dismissed = await states.next()
        let finished = await contents.next()
        let done = await states.next()
        precondition(final?.state == last && dismissed == .dismissed && finished == nil && done == nil)
        await active.update(initial)
        precondition(active.content.state == last && active.activityState == .dismissed)
        precondition(Activity<Parcel>.activities.isEmpty)
        let expiring = try Activity.request(attributes: Other(), contentState: 12)
        let expiration = expiring.activityStateUpdates.makeAsyncIterator()
        await expiring.update(.init(state: 13, staleDate: Date(timeIntervalSinceNow: 0.2)))
        let timed = await expiration.next()
        precondition(timed == .stale && expiring.activityState == .stale)
        await expiring.end(nil, dismissalPolicy: .immediate)
        do {
            _ = try Activity.request(attributes: parcel, content: initial, pushType: .token)
            fatalError("remote activity was accepted")
        } catch ActivityAuthorizationError.unsupported {}
        FileHandle.standardError.write(Data("PASS: local activity lifecycle and remote push rejection\n".utf8))
    }
}
