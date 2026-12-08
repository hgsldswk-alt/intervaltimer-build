import SwiftUI
import UIKit

struct Preferences: Codable {
    var sound = true
    var haptics = true
    var voice = false
    var lockNotices = false
    var advancedNotices: Bool? = nil
    var theme: TimerTheme? = nil
    var liveCountdown: Bool? = nil
}

@MainActor
final class AppModel: ObservableObject {
    enum LoadState: Equatable { case loading, ready, failed }

    struct SampleConfirmation {
        let id = UUID()
        let feature: PremiumFeature
        let routeID: String?
        let action: (Bool) -> Void
    }

    let purchases = Purchases()
    private let store = WorkoutStore()
    private let notices = WorkoutNotices()
    private lazy var cues = WorkoutCues()
    @Published private(set) var data = WorkoutData()
    @Published private(set) var loadState = LoadState.loading
    @Published private(set) var clock = ClockReading.now()
    @Published private(set) var selectedID = Plan.presets[0].id
    @Published private(set) var preferences = Preferences()
    @Published private(set) var noticePermission = NoticePermission.unknown
    @Published private(set) var busy = false
    @Published private(set) var ratingPending = false
    @Published private(set) var copied: String?
    @Published private(set) var finishBlocked = false
    @Published private(set) var collectionID: UUID?
    @Published private(set) var usedSamples: Set<String> = []
    @Published private(set) var sampleConfirmation: SampleConfirmation?
    @Published private(set) var pendingSamples: Set<PremiumFeature> = []
    @Published private(set) var sampleTheme: TimerTheme?
    @Published var result: WorkoutRecord?
    @Published var message: String?
    private var scene = ScenePhase.inactive
    private var checkpointPending = false
    private var lastStageIndex: Int?
    private var fixtureClock: ClockReading?
    private var ratingVersion = ""
    private var alreadyRequestedRating = false
    private var copyTask: Task<Void, Never>?
    private let preferencesKey = "interval.preferences"
    private let ratingKey = "interval.ratingVersion"
    private let samplesKey = "interval.premiumSamples"
    private let liveActivity = WorkoutActivity()

    var selected: Plan { data.allPlans.first { $0.id == selectedID } ?? Plan.presets[0] }
    var alternatives: [Plan] {
        data.allPlans.filter { $0.id != selectedID && (collectionID == nil || $0.collectionID == collectionID) }
    }
    var collections: [PlanCollection] { data.collections ?? [] }
    var canAddPlan: Bool { PremiumPolicy.canAddPlan(count: data.plans.count, hasPro: purchases.hasPro) }
    var theme: TimerTheme { sampleTheme ?? (purchases.hasPro ? preferences.theme : nil) ?? .lime }
    var liveActivityAvailable: Bool { liveActivity.isAvailable }
    var snapshot: SessionSnapshot? { data.session }
    var elapsed: TimeInterval { snapshot?.progress(at: clock) ?? 0 }
    var orderedRecords: [WorkoutRecord] { data.records.sorted { $0.startedAt > $1.startedAt } }

    func initialize() async {
        guard loadState != .ready, !busy else { return }
        busy = true
        loadState = .loading
        defer { busy = false }
        if !Launch.testing {
            let key = preferencesKey
            let loaded = await Task.detached(priority: .utility) {
                UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) }
            }.value
            preferences = loaded ?? Preferences()
            preferences.advancedNotices = preferences.advancedNotices ?? preferences.lockNotices
            usedSamples = Set(UserDefaults.standard.stringArray(forKey: samplesKey) ?? [])
        } else {
            let key = samplesKey + "." + (ProcessInfo.processInfo.environment["INTERVAL_TEST_STORE"] ?? "default")
            if Launch.flag("-reset") { UserDefaults.standard.removeObject(forKey: key) }
            usedSamples = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        }
        ratingVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        alreadyRequestedRating = !Launch.testing && UserDefaults.standard.string(forKey: ratingKey) == ratingVersion
        async let startPurchases: Void = purchases.initialize()
        noticePermission = await notices.authorization()
        do {
            var loaded = try await store.load(seed: fixtures())
            clock = readClock()
            if var session = loaded.session {
                let finished = loaded.records.contains { $0.id == session.id }
                session.restore(at: clock)
                loaded.session = session
                if finished || session.progress(at: clock) >= Double(session.plan.parameters.total) {
                    result = loaded.finish(session, at: clock, completed: true)
                }
                try await store.save(loaded)
            }
            data = loaded
            selectedID = data.allPlans.first { $0.id == data.lastPlanID }?.id ?? Plan.presets[0].id
            if Launch.flag("-result-shot") { result = data.records.first }
            ratingPending = data.completedCount >= 5 && !alreadyRequestedRating
            await startPurchases
            loadState = .ready
            if let snapshot, scene == .active, !Launch.flag("-stage-shot") {
                setIdleTimer(snapshot.running)
            }
            synchronizeStage()
            scheduleNotices()
            updateActivity()
        } catch {
            loadState = .failed
        }
        await startPurchases
    }

    func didChangeScene(_ phase: ScenePhase) async {
        scene = phase
        guard loadState == .ready else { return }
        if phase == .active {
            clock = readClock()
            synchronizeStage()
            setIdleTimer(snapshot?.running == true)
            if let snapshot, elapsed >= Double(snapshot.plan.parameters.total) {
                await finish(completed: true, cue: false)
            }
            let newPermission = await notices.authorization()
            guard scene == .active else { return }
            noticePermission = newPermission
            if !Launch.isFree, !Launch.testing { Task { await purchases.refresh() } }
        } else {
            setIdleTimer(false)
            cues.stop()
            checkpointPending = checkpointPending || snapshot?.running == true
            scheduleNotices()
            await flushCheckpoint()
            return
        }
        scheduleNotices()
        if phase == .active { updateActivity() }
    }

    func tick() async {
        guard scene == .active, !busy, !finishBlocked, let snapshot, snapshot.running else { return }
        clock = readClock()
        let timeline = Timeline(snapshot.plan.parameters)
        guard elapsed < Double(timeline.total) else {
            await finish(completed: true, cue: lastStageIndex != nil)
            return
        }
        if let stage = timeline.signal(after: lastStageIndex, at: elapsed) {
            signal(stage.kind.title, session: snapshot)
        }
        lastStageIndex = timeline.stage(at: elapsed)?.index
    }

    func select(_ plan: Plan) { selectedID = plan.id }

    func selectCollection(_ id: UUID?) {
        collectionID = id
        if let id, let plan = data.plans.first(where: { $0.collectionID == id }) { select(plan) }
    }

    func addCollection(_ name: String) async -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard purchases.hasPro, !normalized.isEmpty, normalized.count <= 40 else { return false }
        let collection = PlanCollection(id: UUID(), name: normalized)
        var next = data
        next.collections = collections + [collection]
        guard await commit(next) else { return false }
        selectCollection(collection.id)
        return true
    }

    @discardableResult
    func start(_ plan: Plan, showLive: Bool = false) async -> Bool {
        guard snapshot == nil, plan.parameters.isValid else { return false }
        var next = data
        let now = readClock()
        let session = makeSession(plan, at: now)
        next.session = session
        next.lastPlanID = plan.id
        guard await commit(next) else { return false }
        started(session, showLive: showLive)
        return true
    }

    func togglePause() async {
        guard var snapshot else { return }
        let now = readClock()
        if snapshot.progress(at: now) >= Double(snapshot.plan.parameters.total) {
            await finish(completed: true, cue: scene == .active)
            return
        }
        snapshot.mark(at: now, running: !snapshot.running)
        var next = data
        next.session = snapshot
        guard await commit(next) else { return }
        clock = readClock()
        setIdleTimer(snapshot.running && scene == .active)
        synchronizeStage()
        scheduleNotices()
        updateActivity()
        if !snapshot.running { cues.stop() }
    }

    func finish(completed: Bool, cue: Bool = false) async {
        guard !busy, let snapshot else { return }
        let now = readClock()
        let naturallyCompleted = completed || snapshot.progress(at: now) >= Double(snapshot.plan.parameters.total)
        var next = data
        let record = next.finish(snapshot, at: now, completed: naturallyCompleted)
        guard await commit(next) else {
            if naturallyCompleted {
                finishBlocked = true
                setIdleTimer(false)
                cues.stop()
                notices.replace(for: nil, enabled: false, sound: false)
            }
            return
        }
        finishBlocked = false
        result = record
        sampleTheme = nil
        if record.completed, data.completedCount >= 5, !alreadyRequestedRating { ratingPending = true }
        setIdleTimer(false)
        scheduleNotices()
        updateActivity()
        if cue, scene == .active, record.completed { signal(L.t("result.completed"), session: snapshot) }
        else { cues.stop() }
    }

    func save(_ parameters: PlanParameters, editing source: Plan?) async -> Bool {
        guard parameters.isValid else { return false }
        var next = data
        let plan: Plan
        if let source, let index = next.plans.firstIndex(where: { $0.id == source.id }) {
            plan = Plan(id: source.id, parameters: parameters, collectionID: source.collectionID)
            next.plans[index] = plan
        } else {
            let collection = purchases.hasPro ? collectionID : nil
            guard canAddPlan || next.matchingPlan(parameters, in: collection) != nil else { return false }
            plan = next.importing(parameters, into: collection)
        }
        guard await commit(next) else { return false }
        selectedID = plan.id
        return true
    }

    func removePlan(_ plan: Plan) async -> Bool {
        guard data.plans.contains(where: { $0.id == plan.id }) else { return false }
        var next = data
        next.plans.removeAll { $0.id == plan.id }
        if next.lastPlanID == plan.id { next.lastPlanID = nil }
        guard await commit(next) else { return false }
        if selectedID == plan.id { select(alternatives.first ?? Plan.presets[0]) }
        return true
    }

    func canImport(_ parameters: PlanParameters) -> Bool {
        canAddPlan || data.matchingPlan(parameters, in: purchases.hasPro ? collectionID : nil) != nil
    }

    func importPlan(_ parameters: PlanParameters, start shouldStart: Bool) async -> Bool {
        guard parameters.isValid, canImport(parameters), !shouldStart || snapshot == nil else { return false }
        var next = data
        let plan = next.importing(parameters, into: purchases.hasPro ? collectionID : nil)
        if shouldStart {
            next.session = makeSession(plan, at: readClock())
            next.lastPlanID = plan.id
        }
        guard await commit(next) else { return false }
        selectedID = plan.id
        if shouldStart, let session = next.session { started(session) }
        return true
    }

    func hasSample(_ feature: PremiumFeature) -> Bool { !usedSamples.contains(feature.rawValue) }

    func requestSampleConfirmation(_ feature: PremiumFeature, routeID: String?, action: @escaping (Bool) -> Void) {
        guard sampleConfirmation == nil else { return }
        sampleConfirmation = SampleConfirmation(feature: feature, routeID: routeID, action: action)
    }

    func resolveSampleConfirmation(_ id: UUID, confirmed: Bool) {
        guard let request = sampleConfirmation, request.id == id else { return }
        sampleConfirmation = nil
        guard confirmed else { return }
        if purchases.hasPro { request.action(false) }
        else if hasSample(request.feature) { request.action(true) }
    }

    func useSample(_ feature: PremiumFeature) {
        guard usedSamples.insert(feature.rawValue).inserted else { return }
        let store = ProcessInfo.processInfo.environment["INTERVAL_TEST_STORE"] ?? "default"
        let key = Launch.testing ? samplesKey + "." + store : samplesKey
        UserDefaults.standard.set(usedSamples.sorted(), forKey: key)
    }

    func stageSample(_ feature: PremiumFeature) { pendingSamples.insert(feature) }
    func cancelSample(_ feature: PremiumFeature) { pendingSamples.remove(feature) }

    func showLiveCountdown(sample: Bool) {
        guard liveActivityAvailable else { message = "widgets.unavailable"; return }
        if sample { stageSample(.lockWidget) }
        else { updatePreference(\.liveCountdown, to: true) }
        if snapshot != nil { updateActivity(start: true) }
    }

    func changeTheme(_ value: TimerTheme, sample: Bool) {
        if sample {
            sampleTheme = value
            useSample(.theme)
        } else {
            sampleTheme = nil
            if purchases.hasPro { updatePreference(\.theme, to: value) }
        }
    }

    func updatePreference<Value>(_ keyPath: WritableKeyPath<Preferences, Value>, to value: Value) {
        preferences[keyPath: keyPath] = value
        if !Launch.testing, let bytes = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(bytes, forKey: preferencesKey)
        }
        scheduleNotices()
    }

    func setLockNotices(_ enabled: Bool) async {
        if enabled {
            noticePermission = await notices.request()
            updatePreference(\.lockNotices, to: true)
        } else {
            updatePreference(\.lockNotices, to: false)
        }
    }

    func enableAdvancedNotices(sample: Bool) async {
        noticePermission = await notices.request()
        guard noticePermission == .allowed || Launch.testing else { return }
        updatePreference(\.lockNotices, to: true)
        if sample { stageSample(.reminders) }
        else { updatePreference(\.advancedNotices, to: true) }
    }

    func copy(_ value: String, notice: String) {
        UIPasteboard.general.string = value
        copied = notice
        copyTask?.cancel()
        copyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self?.copied = nil }
        }
    }

    func markRatingRequested() {
        alreadyRequestedRating = true
        ratingPending = false
        if !Launch.testing { UserDefaults.standard.set(ratingVersion, forKey: ratingKey) }
    }

    private func commit(_ next: WorkoutData, quiet: Bool = false) async -> Bool {
        guard !busy, loadState == .ready else { return false }
        busy = true
        defer {
            busy = false
            if checkpointPending { Task { await flushCheckpoint() } }
        }
        do {
            try await store.save(next)
            data = next
            return true
        } catch {
            if !quiet && message == nil { message = "error.save" }
            return false
        }
    }

    func dismissError() { message = nil }

    func retrySave() async {
        message = nil
        guard let snapshot,
              snapshot.progress(at: readClock()) >= Double(snapshot.plan.parameters.total) else { return }
        await finish(completed: true)
    }

    private func flushCheckpoint() async {
        guard checkpointPending, !busy else { return }
        checkpointPending = false
        guard var snapshot, snapshot.running else { return }
        snapshot.mark(at: readClock(), running: true)
        var next = data
        next.session = snapshot
        _ = await commit(next, quiet: true)
    }

    private func readClock() -> ClockReading { fixtureClock ?? .now() }

    private func makeSession(_ plan: Plan, at now: ClockReading) -> SessionSnapshot {
        var session = SessionSnapshot(plan: plan, at: now, voice: purchases.hasPro
                                      ? preferences.voice : pendingSamples.contains(.voice))
        if !purchases.hasPro, pendingSamples.contains(.reminders),
           preferences.lockNotices, noticePermission == .allowed || Launch.testing {
            session.advancedNoticeSample = true
        }
        return session
    }

    private func started(_ session: SessionSnapshot, showLive: Bool = false) {
        if session.voice, pendingSamples.remove(.voice) != nil, !purchases.hasPro { useSample(.voice) }
        if session.advancedNoticeSample == true {
            cancelSample(.reminders)
            useSample(.reminders)
        }
        selectedID = session.plan.id
        result = nil
        clock = readClock()
        synchronizeStage()
        setIdleTimer(scene == .active)
        scheduleNotices()
        updateActivity(start: showLive || pendingSamples.contains(.lockWidget)
                       || (purchases.hasPro && preferences.liveCountdown == true))
        if scene == .active, let stage = Timeline(session.plan.parameters).stage(at: elapsed) {
            signal(stage.kind.title, session: session)
        }
    }

    private func setIdleTimer(_ enabled: Bool) { UIApplication.shared.isIdleTimerDisabled = enabled }
    private func synchronizeStage() {
        lastStageIndex = snapshot.flatMap { Timeline($0.plan.parameters).stage(at: elapsed)?.index }
    }
    private func scheduleNotices() {
        notices.replace(for: snapshot,
                        enabled: preferences.lockNotices && noticePermission == .allowed && !finishBlocked,
                        sound: preferences.sound,
                        advanced: snapshot?.advancedNoticeSample == true
                            || (purchases.hasPro && preferences.advancedNotices == true))
    }

    private func updateActivity(start: Bool = false) {
        let started = liveActivity.update(finishBlocked ? nil : snapshot, at: readClock(), start: start)
        if start, snapshot != nil, !started { message = "widgets.unavailable" }
        if started,
           pendingSamples.remove(.lockWidget) != nil, !purchases.hasPro { useSample(.lockWidget) }
    }
    private func signal(_ title: String, session: SessionSnapshot) {
        cues.play(title, spoken: session.voice, sound: preferences.sound || (preferences.voice && !session.voice),
                  haptic: preferences.haptics)
    }

    private func fixtures() -> WorkoutData {
        guard Launch.testing else { return WorkoutData() }
        let plan = Plan.presets[0]
        let now = ClockReading.now()
        var value = WorkoutData()
        if Launch.flag("-over-plan-limit") {
            for n in 1...4 { _ = value.importing(PlanParameters(name: "Custom \(n)")) }
            value.lastPlanID = value.plans.first?.id
        }
        if Launch.flag("-home-shot") { value.lastPlanID = plan.id }
        if Launch.flag("-stage-shot") {
            fixtureClock = now
            var session = SessionSnapshot(plan: plan, at: now, voice: false)
            session.elapsed = 144
            value.session = session
            value.lastPlanID = plan.id
        }
        let count = Launch.flag("-milestone") ? 9 : Launch.flag("-history-shot") ? 3 : Launch.flag("-result-shot") ? 1 : 0
        for day in 0..<count {
            let age = Double(count - day) * 86_400
            let start = ClockReading(wall: now.wall.addingTimeInterval(-age), continuous: now.continuous - age)
            let session = SessionSnapshot(plan: plan, at: start, voice: false)
            _ = value.finish(session, at: ClockReading(wall: start.wall.addingTimeInterval(470),
                                                        continuous: start.continuous + 470), completed: true)
        }
        if Launch.flag("-old-history") {
            let day = now.wall.addingTimeInterval(-14 * 86_400)
            let start = ClockReading(wall: day, continuous: now.continuous - 14 * 86_400)
            let old = Plan(id: UUID(), parameters: PlanParameters(name: "Older workout"))
            let session = SessionSnapshot(plan: old, at: start, voice: false)
            _ = value.finish(session, at: ClockReading(wall: day.addingTimeInterval(470),
                                                       continuous: start.continuous + 470), completed: true)
        }
        return value
    }
}
