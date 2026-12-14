import Foundation

enum PremiumFeature: String, Hashable {
    case history, charts, planExport, report, scoreImage, voice, theme, reminders, homeWidget, lockWidget
}

enum PremiumPolicy {
    static let freePlanLimit = 3
    static let freeHistoryInterval: TimeInterval = 7 * 86_400

    static func canAddPlan(count: Int, hasPro: Bool) -> Bool {
        hasPro || count < freePlanLimit
    }

    static func showsRecord(_ record: WorkoutRecord, at now: Date, hasPro: Bool) -> Bool {
        hasPro || record.startedAt >= now.addingTimeInterval(-freeHistoryInterval)
    }
}

enum FirstLaunchOffer {
    private static let key: String = {
        let base = "interval.firstLaunchOfferHandled"
        guard Launch.testing else { return base }
        let store = ProcessInfo.processInfo.environment["INTERVAL_TEST_STORE"] ?? "default"
        return base + "." + store
    }()

    static func registerInstallation(existing: Bool, in defaults: UserDefaults = .standard) {
        if defaults.object(forKey: key) == nil { defaults.set(existing, forKey: key) }
    }

    static func isPending(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool == false
    }

    static func markHandled(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }

    static func resetForUITests() {
        if Launch.flag("-reset") { UserDefaults.standard.removeObject(forKey: key) }
    }
}
