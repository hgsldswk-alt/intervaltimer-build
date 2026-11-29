import ActivityKit
import Foundation

struct WorkoutActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let end: Date?
        let seconds: Int
    }

    let workoutID: UUID
    let title: String
}

enum WidgetDestination: String {
    case home, short, long, live

    var url: URL? { URL(string: "intervaltimer-widget://\(rawValue)") }
}
