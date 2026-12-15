import ActivityKit
import Foundation
import iWalkCore

/// Starts, updates and ends the lock-screen / Dynamic Island Live Activity.
/// Updated locally (no push), throttled to about every 7 seconds to save battery.
@Observable
final class LiveActivityController {
    private var activity: Activity<RouteActivityAttributes>?
    private var lastUpdate = Date.distantPast
    private let minInterval: TimeInterval = 7

    var isRunning: Bool { activity != nil }

    init() {
        // A walk can't still be going when the app launches (a running walk keeps the app alive),
        // so anything on the Lock Screen now is left over from a crash or a force quit.
        Self.endAll(except: nil)
    }

    /// Ends every iWalk Live Activity but `keep`, at once.
    private static func endAll(except keep: Activity<RouteActivityAttributes>?) {
        for old in Activity<RouteActivityAttributes>.activities where old.id != keep?.id {
            nonisolated(unsafe) let target = old
            Task { await target.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Must be called while the app is on screen.
    func start(routeName: String, activity kind: ActivityKind, state: RouteActivityAttributes.ContentState) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        Self.endAll(except: nil)
        do {
            activity = try Activity.request(
                attributes: RouteActivityAttributes(routeName: routeName, activity: kind),
                content: .init(state: state, staleDate: nil),
                pushType: nil
            )
            lastUpdate = .now
        } catch {
            print("Live Activity request failed: \(error)")
        }
    }

    func update(_ state: RouteActivityAttributes.ContentState, force: Bool = false) {
        guard let activity else { return }
        let now = Date.now
        guard force || now.timeIntervalSince(lastUpdate) >= minInterval else { return }
        lastUpdate = now
        // Activity is not Sendable in the SDK; it is only touched from here and end().
        nonisolated(unsafe) let target = activity
        Task {
            await target.update(.init(state: state, staleDate: now.addingTimeInterval(120)))
        }
    }

    /// Removes it from the Lock Screen and Dynamic Island straight away when the walk stops.
    func end(_ state: RouteActivityAttributes.ContentState?) {
        let current = activity
        activity = nil
        if let current {
            nonisolated(unsafe) let target = current
            Task {
                let content = state.map { ActivityContent(state: $0, staleDate: nil) }
                await target.end(content, dismissalPolicy: .immediate)
            }
        }
        Self.endAll(except: current)
    }
}
