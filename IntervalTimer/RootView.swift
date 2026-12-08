import SwiftUI
import StoreKit
import UniformTypeIdentifiers

typealias PremiumAction = (PremiumFeature, @escaping (Bool) -> Void) -> Void

struct RootView: View {
    enum Tab: String, CaseIterable {
        case timer, records, settings
        var icon: String {
            switch self {
            case .timer: "stopwatch"
            case .records: "list.bullet.rectangle"
            case .settings: "gearshape"
            }
        }
    }

    enum Route: Identifiable {
        case edit(Plan?), transfer(Plan?), share(Plan), paywall, privacy, activity(SharePayload)
        case history, charts, collections
        var id: String {
            switch self {
            case .edit: "edit"
            case .transfer: "transfer"
            case .share: "share"
            case .paywall: "paywall"
            case .privacy: "privacy"
            case .activity: "activity"
            case .history: "history"
            case .charts: "charts"
            case .collections: "collections"
            }
        }
    }

    @ObservedObject var purchases: Purchases
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.requestReview) private var requestReview
    @State private var tab = Tab.timer
    @State private var historicalRecord: WorkoutRecord?
    @State private var route: Route?
    @State private var pendingRoute: Route?
    @State private var pendingFileURL: URL?
    @State private var widgetDestination: WidgetDestination?
    @State private var readingID = UUID()
    @State private var initialRouteHandled = false
    @State private var showsFirstLaunchOffer = false
    @State private var returnedToIdleHome = false
    @State private var preparingShare = false

    private var ratingEligible: Bool {
        scene == .active && returnedToIdleHome && model.ratingPending && tab == .timer
            && model.snapshot == nil && model.result == nil && historicalRecord == nil
            && !showsFirstLaunchOffer && route == nil && pendingRoute == nil && model.sampleConfirmation == nil
            && !preparingShare && model.message == nil && !model.busy
    }

    var body: some View {
        content
            .foregroundStyle(Palette.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background.ignoresSafeArea())
            .tint(model.theme.accent)
            .background { PremiumSampleAlert(model: model).frame(width: 0, height: 0) }
            .sheet(item: $route, onDismiss: presentPendingRoute) { item in
                sheet(item)
                    .modifier(WorkoutErrorNotice(model: model))
                    .interactiveDismissDisabled(model.sampleConfirmation?.routeID == item.id)
            }
            .overlay(alignment: .top) {
                if let copied = model.copied, route == nil {
                    Text(L.t(copied)).font(.subheadline.weight(.semibold))
                        .padding(.vertical, 8).padding(.horizontal, 16)
                        .background(Palette.surface, in: Capsule())
                        .padding(.top, 5).allowsHitTesting(false)
                }
            }
            .modifier(WorkoutErrorNotice(model: model, enabled: route == nil))
            .onChange(of: route?.id) { _, id in
                if let request = model.sampleConfirmation, request.routeID != id {
                    model.resolveSampleConfirmation(request.id, confirmed: false)
                }
            }
            .task {
                await model.didChangeScene(scene)
                await model.initialize()
            }
            .task(id: model.loadState) {
                guard model.loadState == .ready, !initialRouteHandled else { return }
                showsFirstLaunchOffer = !Launch.flag("-paywall") && purchases.shouldShowFirstLaunchOffer
                initialRouteHandled = true
                guard !showsFirstLaunchOffer else { return }
                if Launch.flag("-paywall") { route = .paywall }
                if Launch.flag("-test-file") { await openFixtureFile() }
                handlePendingLinks()
            }
            .onChange(of: scene) { _, phase in Task { await model.didChangeScene(phase) } }
            .onChange(of: purchases.hasPro) { _, hasPro in
                if !hasPro { model.selectCollection(nil) }
            }
            .onOpenURL(perform: openURL)
            .task(id: model.snapshot?.id) {
                guard model.snapshot != nil else { return }
                while !Task.isCancelled {
                    await model.tick()
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
            .task(id: ratingEligible) {
                guard ratingEligible else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, ratingEligible else { return }
                if !Launch.testing { requestReview() }
                model.markRatingRequested()
            }
    }

    @ViewBuilder private var content: some View {
        switch model.loadState {
        case .loading:
            loadingView
        case .failed:
            VStack(alignment: .leading, spacing: 20) {
                PageHeading(title: L.t("error.load"))
                Text(L.t("error.loadHelp")).foregroundStyle(Palette.muted)
                ActionButton(title: L.t("common.retry"), id: "load.retry") {
                    Task { await model.initialize() }
                }
            }
            .pageInsets()
        case .ready:
            if !initialRouteHandled {
                loadingView
            } else if showsFirstLaunchOffer {
                PaywallView(purchases: purchases, firstLaunch: true) {
                    showsFirstLaunchOffer = false
                    handlePendingLinks()
                }
                .onAppear { FirstLaunchOffer.markHandled() }
            } else if let snapshot = model.snapshot {
                ActiveView(session: snapshot)
            } else if let record = model.result ?? historicalRecord {
                ResultView(record: record, fromHistory: model.result == nil, share: shareScore) {
                    if model.result != nil {
                        model.result = nil
                        tab = .timer
                        returnedToIdleHome = record.milestone == nil
                    } else {
                        historicalRecord = nil
                    }
                }
            } else {
                VStack(spacing: 0) {
                    tabContent.frame(maxWidth: .infinity, maxHeight: .infinity)
                    tabBar
                }
            }
        }
    }

    private var loadingView: some View {
        ProgressView(L.t("common.loading")).tint(Palette.accent)
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .timer:
            HomeView {
                openEditor(model.selected)
            } share: {
                route = .share(model.selected)
            } create: {
                openEditor(nil)
            } importPlan: {
                route = .transfer(nil)
            } collections: {
                if purchases.hasPro { route = .collections }
                else { openPaywall() }
            }
        case .records:
            RecordsView(fullHistory: purchases.hasPro, open: { historicalRecord = $0 }, history: {
                performPremium(.history) { sample in
                    if sample { model.useSample(.history) }
                    route = .history
                }
            }, charts: {
                performPremium(.charts) { sample in
                    if sample { model.useSample(.charts) }
                    route = .charts
                }
            }, report: {
                performPremium(.report, action: exportReport)
            })
        case .settings:
            SettingsView(purchases: purchases, premium: performPremium, paywall: openPaywall,
                         privacy: { route = .privacy }, export: { exportPlans(model.data.allPlans) },
                         recommend: recommend)
        }
    }

    private var tabBar: some View {
        VStack(spacing: 3) {
            Rule()
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button {
                        tab = item
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.icon).font(.system(size: 17, weight: .medium))
                                .accessibilityHidden(true)
                            Text(L.t("tab." + item.rawValue)).font(.caption.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity, minHeight: 47)
                        .contentShape(Rectangle())
                        .foregroundStyle(tab == item ? Palette.accent : Palette.muted)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("tab." + item.rawValue)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, Palette.inset)
        .background(Palette.background)
    }

    private func openEditor(_ plan: Plan?) {
        guard !model.busy else { return }
        if model.canAddPlan || model.data.plans.contains(where: { $0.id == plan?.id }) { route = .edit(plan) }
        else { openPaywall() }
    }

    @ViewBuilder private func sheet(_ route: Route) -> some View {
        switch route {
        case .edit(let plan):
            PlanEditor(plan: plan, upgrade: openPaywall) { self.route = nil }
        case .transfer(let file):
            ImportSheet(file: file, upgrade: openPaywall) {
                self.route = nil
                returnedToIdleHome = false
                tab = .timer
                historicalRecord = nil
            } close: { self.route = nil }
        case .share(let plan):
            PlanShareSheet(plan: plan) {
                exportPlans([plan])
            } close: { self.route = nil }
            .presentationDetents([.medium, .large])
        case .paywall:
            PaywallView(purchases: purchases) { self.route = nil }
        case .privacy:
            SheetFrame(title: L.t("settings.privacy"), id: "privacy.title", close: { self.route = nil }) {
                Text(L.t("privacy.body")).font(.body).foregroundStyle(Palette.muted)
            }
        case .activity(let payload):
            SystemShare(payload: payload)
        case .history:
            FullHistoryView(share: shareScore) { self.route = nil }
        case .charts:
            SheetFrame(title: L.t("records.charts"), id: "charts.title", close: { self.route = nil }) {
                WorkoutCharts(records: model.orderedRecords)
            }
        case .collections:
            CollectionView { self.route = nil }
        }
    }

    private func openURL(_ url: URL) {
        if url.scheme == "intervaltimer-widget", let host = url.host,
           let destination = WidgetDestination(rawValue: host) {
            widgetDestination = destination
            handleWidget()
        } else {
            readFile(url)
        }
    }

    private func handleWidget() {
        guard initialRouteHandled, !showsFirstLaunchOffer, let destination = widgetDestination else { return }
        widgetDestination = nil
        tab = .timer
        historicalRecord = nil
        model.result = nil
        switch destination {
        case .home: break
        case .short, .long:
            guard model.snapshot == nil else { return }
            performPremium(.homeWidget) { sample in
                Task {
                    let plan = Plan.presets[destination == .short ? 1 : 2]
                    if await model.start(plan), sample { model.useSample(.homeWidget) }
                }
            }
        case .live:
            performPremium(.lockWidget) { model.showLiveCountdown(sample: $0) }
        }
    }

    private func handlePendingLinks() {
        if let url = pendingFileURL {
            pendingFileURL = nil
            readFile(url)
        }
        handleWidget()
    }

    private func readFile(_ url: URL) {
        guard url.isFileURL else { return }
        guard initialRouteHandled, !showsFirstLaunchOffer else {
            pendingFileURL = url
            return
        }
        let ticket = UUID()
        readingID = ticket
        Task {
            let parameters = await Task.detached(priority: .userInitiated) { try? PlanFiles.read(url) }.value
            guard readingID == ticket else { return }
            guard let parameters else { model.message = "import.invalid"; return }
            route = .transfer(Plan(id: UUID(), parameters: parameters))
        }
    }

    private func openPaywall() { present(.paywall) }

    private func performPremium(_ feature: PremiumFeature, action: @escaping (Bool) -> Void) {
        guard model.sampleConfirmation == nil else { return }
        if purchases.hasPro { action(false) }
        else if model.hasSample(feature) {
            let sourceRouteID = route?.id
            model.requestSampleConfirmation(feature, routeID: sourceRouteID) { sample in
                guard route?.id == sourceRouteID else { return }
                action(sample)
            }
        }
        else { openPaywall() }
    }

    private func exportPlans(_ plans: [Plan]) {
        performPremium(.planExport) { sample in
            exportFile(sample ? .planExport : nil) { try PlanFiles.export(plans) }
        }
    }

    private func exportReport(sample: Bool) {
        let records = model.orderedRecords
        exportFile(sample ? .report : nil) { [try PlanFiles.exportReport(records)] }
    }

    private func exportFile(_ sample: PremiumFeature?, prepare: @escaping @Sendable () throws -> [URL]) {
        guard !preparingShare else { return }
        preparingShare = true
        Task {
            defer { preparingShare = false }
            let urls = await Task.detached(priority: .userInitiated) { try? prepare() }.value
            guard let urls else { model.message = "error.export"; return }
            if let sample { model.useSample(sample) }
            present(.activity(SharePayload(items: urls, files: urls)))
        }
    }

    private func present(_ next: Route) {
        if route != nil {
            pendingRoute = next
            route = nil
        } else {
            route = next
        }
    }

    private func presentPendingRoute() {
        guard let next = pendingRoute else { return }
        pendingRoute = nil
        route = next
    }

    private func recommend() {
        var items: [Any] = [L.t("share.recommend")]
        if let url = Launch.appStoreURL { items.append(url) }
        route = .activity(SharePayload(items: items))
    }

    private func shareScore(_ record: WorkoutRecord, _ milestone: Bool) {
        performPremium(.scoreImage) { sample in
            renderScore(record, milestone: milestone, sample: sample)
        }
    }

    private func renderScore(_ record: WorkoutRecord, milestone: Bool, sample: Bool) {
        guard !preparingShare else { return }
        preparingShare = true
        Task { @MainActor in
            defer { preparingShare = false }
            guard let image = ScoreCard.image(record: record, milestone: milestone) else {
                model.message = "error.export"
                return
            }
            let file = await Task.detached(priority: .userInitiated) { () -> URL? in
                guard let bytes = image.pngData() else { return nil }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Interval-\(UUID().uuidString).png")
                do {
                    try bytes.write(to: url, options: .atomic)
                    return url
                } catch { return nil }
            }.value
            guard let file else { model.message = "error.export"; return }
            if sample { model.useSample(.scoreImage) }
            present(.activity(SharePayload(items: [file, ScoreCard.caption(record, milestone: milestone)], files: [file])))
        }
    }

    private func openFixtureFile() async {
        let urls = await Task.detached {
            try? PlanFiles.export([Plan(id: UUID(), parameters: PlanParameters(name: "File fixture", work: 5,
                                                                                rounds: 2, prepare: 0))])
        }.value
        if let url = urls?.first { readFile(url) }
    }
}

private struct WorkoutErrorNotice: ViewModifier {
    @ObservedObject var model: AppModel
    var enabled = true

    func body(content: Content) -> some View {
        content.alert(L.t("common.notice"), isPresented: Binding(
            get: { enabled && model.message != nil }, set: { if !$0 { model.dismissError() } }
        )) {
            if model.finishBlocked {
                Button(L.t("common.retry")) { Task { await model.retrySave() } }
                    .accessibilityIdentifier("error.retry")
            }
            Button(L.t("common.close"), role: .cancel) { model.dismissError() }
                .accessibilityIdentifier("error.close")
        } message: {
            Text(L.t(model.message ?? "error.save"))
        }
    }
}
