import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @ObservedObject var purchases: Purchases
    let premium: PremiumAction
    let paywall: () -> Void
    let privacy: () -> Void
    let export: () -> Void
    let recommend: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                PageHeading(title: L.t("tab.settings"))
                if !Launch.isFree {
                    Button(action: paywall) {
                        PremiumHero(compact: true, unlocked: purchases.entitlement?.purchasedPro == true)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("settings.pro")
                    if purchases.entitlement?.purchasedPro != true, purchases.remainingLegacyDays > 0 {
                        Text(L.f("purchase.days", Int64(purchases.remainingLegacyDays)))
                            .font(.footnote).foregroundStyle(Palette.muted)
                    }
                }
                VStack(spacing: 0) {
                    preference("settings.sound", \.sound)
                    preference("settings.voice", displayed: purchases.hasPro
                               ? model.preferences.voice : model.pendingSamples.contains(.voice)) {
                        if model.pendingSamples.contains(.voice) { model.cancelSample(.voice) }
                        else {
                            premium(.voice) { sample in
                                if sample { model.stageSample(.voice) }
                                else { model.updatePreference(\.voice, to: !model.preferences.voice) }
                            }
                        }
                    }
                    preference("settings.haptics", \.haptics)
                    preference("settings.lockNotices", displayed: model.preferences.lockNotices
                               && model.noticePermission == .allowed) {
                        Task { await model.setLockNotices(!(model.preferences.lockNotices && model.noticePermission == .allowed)) }
                    }
                    preference("settings.advancedNotices", displayed: purchases.hasPro
                               ? model.preferences.advancedNotices == true && model.preferences.lockNotices
                               : model.pendingSamples.contains(.reminders)) {
                        if model.pendingSamples.contains(.reminders) { model.cancelSample(.reminders) }
                        else if purchases.hasPro, model.preferences.advancedNotices == true, model.preferences.lockNotices {
                            model.updatePreference(\.advancedNotices, to: false)
                        } else {
                            premium(.reminders) { sample in Task { await model.enableAdvancedNotices(sample: sample) } }
                        }
                    }
                    if model.noticePermission == .denied {
                        HStack(spacing: 8) {
                            Text(L.t("settings.noticeOff")).font(.footnote).foregroundStyle(Palette.muted)
                            Spacer()
                            QuietButton(title: L.t("settings.openSystem"), id: "settings.openSystem", accent: true) {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(L.t("settings.theme")).font(.headline).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 85), spacing: 8)], spacing: 8) {
                        ForEach(TimerTheme.allCases) { theme in
                            Button {
                                if theme == .lime { model.changeTheme(.lime, sample: false) }
                                else if model.theme != theme {
                                    premium(.theme) { model.changeTheme(theme, sample: $0) }
                                }
                            } label: {
                                VStack(spacing: 5) {
                                    Circle().fill(theme.accent).frame(width: 18, height: 18).accessibilityHidden(true)
                                    Text(L.t("theme." + theme.rawValue)).font(.caption.bold()).multilineTextAlignment(.center)
                                }
                                .padding(8).frame(maxWidth: .infinity, minHeight: 48)
                                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(model.theme == theme ? theme.accent : Palette.line) }
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityIdentifier("theme." + theme.rawValue)
                            .accessibilityAddTraits(model.theme == theme ? .isSelected : [])
                        }
                    }
                    if model.sampleTheme != nil {
                        Text(L.t("settings.themeSession")).font(.footnote).foregroundStyle(Palette.muted)
                    }
                }
                VStack(spacing: 0) {
                    row("widgets.shortcuts") {
                        if purchases.hasPro || model.hasSample(.homeWidget) { model.message = "widgets.addHome" }
                        else { paywall() }
                    }
                    preference("widgets.countdown", displayed: purchases.hasPro
                               ? model.preferences.liveCountdown == true : model.pendingSamples.contains(.lockWidget)) {
                        if model.pendingSamples.contains(.lockWidget) { model.cancelSample(.lockWidget) }
                        else if purchases.hasPro, model.preferences.liveCountdown == true {
                            model.updatePreference(\.liveCountdown, to: false)
                        } else {
                            premium(.lockWidget) { model.showLiveCountdown(sample: $0) }
                        }
                    }
                    row("settings.export", action: export)
                    row("settings.recommend", action: recommend)
                    row("settings.privacy", action: privacy)
                }
                if !Launch.isFree {
                    row("settings.restore") { Task { await purchases.restore() } }
                        .disabled(purchases.busy)
                }
            }.pageInsets().padding(.bottom, 15)
        }
        .modifier(PurchaseNotice(purchases: purchases))
    }

    private func preference(_ key: String, _ path: WritableKeyPath<Preferences, Bool>) -> some View {
        let on = model.preferences[keyPath: path]
        return preference(key, displayed: on) { model.updatePreference(path, to: !on) }
    }

    private func preference(_ key: String, displayed on: Bool, action: @escaping () -> Void) -> some View {
        return VStack(spacing: 0) {
            Rule()
            Button(action: action) {
                HStack {
                    Text(L.t(key)).font(.body)
                    Spacer()
                    Capsule().fill(on ? Palette.accent : Palette.line)
                        .frame(width: 42, height: 24)
                        .overlay(alignment: on ? .trailing : .leading) {
                            Circle().fill(on ? Palette.accentInk : Palette.text)
                                .frame(width: 17, height: 17).padding(.horizontal, 4)
                        }
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier(key)
            .accessibilityValue(Text(L.t(on ? "common.on" : "common.off")))
        }
    }

    private func row(_ key: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Rule()
            Button(action: action) {
                HStack {
                    Text(L.t(key)).font(.body)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(Palette.muted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier(key)
        }
    }
}

struct PaywallView: View {
    @ObservedObject var purchases: Purchases
    var firstLaunch = false
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                QuietButton(title: L.t(firstLaunch && !unlocked ? "purchase.continueFree" : "common.close"),
                            id: "sheet.close", accent: firstLaunch, action: close)
            }.padding(.horizontal, Palette.inset)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PremiumHero(unlocked: unlocked)
                    if !unlocked, purchases.remainingLegacyDays > 0 {
                        Text(L.f("purchase.days", Int64(purchases.remainingLegacyDays)))
                            .font(.subheadline.bold()).foregroundStyle(Palette.accent)
                            .accessibilityIdentifier("paywall.legacyDays")
                    }
                    benefits
                    comparison
                }
                .padding(.horizontal, Palette.inset)
                .padding(.bottom, 17)
            }
            offer
        }
        .padding(.top, 12)
        .foregroundStyle(Palette.text)
        .background(Palette.background.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .task { await purchases.loadProducts() }
        .modifier(PurchaseNotice(purchases: purchases))
    }

    private var unlocked: Bool { purchases.entitlement?.purchasedPro == true }

    private var offer: some View {
        let pro = purchases.products.first { $0.id == purchases.proID }
        return VStack(spacing: 6) {
            if unlocked {
                Label(L.t("purchase.unlocked"), systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(Palette.accent)
            } else if let price = pro?.displayPrice ?? (Launch.testing ? L.t("purchase.testPrice") : nil) {
                ActionButton(title: L.f("purchase.buy", price), id: "paywall.buy", icon: "lock.open.fill") {
                    Task { await purchases.purchasePro() }
                }.disabled(purchases.busy)
                Text(L.t("purchase.once")).font(.footnote.weight(.semibold))
            } else if purchases.loadingProducts {
                ProgressView(L.t("purchase.loading"))
            } else {
                Text(L.t("purchase.unavailable")).foregroundStyle(Palette.muted)
                ActionButton(title: L.t("common.retry"), id: "paywall.retry", prominent: false) {
                    Task { await purchases.loadProducts() }
                }
            }
            Text(L.t("purchase.noAds")).font(.footnote).foregroundStyle(Palette.muted)
            QuietButton(title: L.t("settings.restore"), id: "paywall.restore") {
                Task { await purchases.restore() }
            }
            .disabled(purchases.busy)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 11)
        .padding(.horizontal, Palette.inset)
        .background(Palette.background.shadow(.drop(color: .black.opacity(0.26), radius: 12, y: -4)))
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 14) {
            benefit("plans", icon: "square.stack.fill", color: Palette.accent)
            benefit("insights", icon: "chart.bar.xaxis", color: TimerTheme.ocean.accent)
            benefit("export", icon: "square.and.arrow.up", color: TimerTheme.coral.accent)
            benefit("widgets", icon: "iphone.gen3", color: TimerTheme.ocean.accent)
            benefit("cues", icon: "bell.badge.fill", color: TimerTheme.coral.accent)
            benefit("themes", icon: "paintpalette.fill", color: Palette.accent)
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func benefit(_ key: String, icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon).font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t("purchase." + key)).font(.subheadline.bold())
                Text(L.t("purchase." + key + "Detail")).font(.footnote).foregroundStyle(Palette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var comparison: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 11) {
            GridRow {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                Text(L.t("purchase.freeTier")).fontWeight(.semibold)
                Text(L.t("purchase.proTier")).fontWeight(.semibold).foregroundStyle(Palette.accent)
            }
            Rule().gridCellUnsizedAxes(.horizontal)
            comparisonRow("purchase.plans", "purchase.freePlans", "purchase.unlimited")
            comparisonRow("records.full", "purchase.recent", "purchase.all")
            comparisonRow("purchase.widgets", "purchase.defaultWidget", "purchase.all")
            comparisonRow("purchase.cues", "purchase.basic", "purchase.advanced")
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func comparisonRow(_ title: String, _ free: String, _ pro: String) -> some View {
        GridRow {
            Text(L.t(title))
            Text(L.t(free)).foregroundStyle(Palette.muted)
            Text(L.t(pro)).foregroundStyle(Palette.accent)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PremiumHero: View {
    var compact = false
    let unlocked: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { heading; Spacer(minLength: 0); dial }
            VStack(alignment: .leading, spacing: 12) { heading; dial }
        }
        .padding(compact ? 15 : 19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Palette.accentInk)
        .background {
            RoundedRectangle(cornerRadius: 20).fill(LinearGradient(
                colors: [Palette.accent, Color(red: 0.91, green: 0.96, blue: 0.72)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .shadow(color: .black.opacity(0.13), radius: 12, y: 4)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L.t(unlocked ? "purchase.unlocked" : "purchase.title"))
                .font(compact ? .headline : .title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(compact ? "settings.pro.title" : "paywall.title")
            Text(L.t("purchase.pitch"))
                .font(compact ? .footnote : .subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dial: some View {
        ZStack {
            Circle().strokeBorder(Palette.accentInk.opacity(0.22), lineWidth: 3)
            Circle().trim(from: 0, to: 0.74).stroke(
                Palette.accentInk, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(1.5)
            Image(systemName: compact ? "arrow.up.right" : "stopwatch.fill")
                .font(.system(size: compact ? 15 : 29, weight: .semibold))
        }
        .frame(width: compact ? 35 : 65, height: compact ? 35 : 65)
        .accessibilityHidden(true)
    }
}

private struct PurchaseNotice: ViewModifier {
    @ObservedObject var purchases: Purchases
    func body(content: Content) -> some View {
        content.alert(L.t("common.notice"), isPresented: Binding(
            get: { purchases.message != nil }, set: { if !$0 { purchases.message = nil } }
        )) {
            Button(L.t("common.close"), role: .cancel) { purchases.message = nil }
                .accessibilityIdentifier("purchase.closeNotice")
        } message: {
            Text(L.t(purchases.message ?? "purchase.failed"))
        }
    }
}
