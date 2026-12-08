import ActivityKit
import Foundation

@MainActor
final class WorkoutActivity {
    private var updates: Task<Void, Never>?

    var isAvailable: Bool { Launch.testing || ActivityAuthorizationInfo().areActivitiesEnabled }

    @discardableResult
    func update(_ session: SessionSnapshot?, at clock: ClockReading, start: Bool) -> Bool {
        if Launch.testing { return session != nil && start }
        let activities = Activity<WorkoutActivityAttributes>.activities
        let active = activities.first { $0.attributes.workoutID == session?.id }
        let stale = activities.filter { $0.id != active?.id }
        let previous = updates
        if !stale.isEmpty {
            updates = Task {
                await previous?.value
                for activity in stale { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
        guard let session else { return false }
        let remaining = max(0, Double(session.plan.parameters.total) - session.progress(at: clock))
        let end = session.running ? clock.wall.addingTimeInterval(remaining) : nil
        let state = WorkoutActivityAttributes.ContentState(end: end, seconds: Int(ceil(remaining)))
        let content = ActivityContent(state: state, staleDate: end)
        if let active {
            let previous = updates
            updates = Task {
                await previous?.value
                await active.update(content)
            }
            return true
        }
        guard start, isAvailable else { return false }
        let attributes = WorkoutActivityAttributes(workoutID: session.id, title: session.plan.name)
        return (try? Activity.request(attributes: attributes, content: content, pushType: nil)) != nil
    }
}
