import NotchKit
import SwiftUI
import UpdaterCore

struct UpdaterTabView: View {
    @ObservedObject var model: UpdaterModel
    @State private var showingSettings = false
    @State private var showingAdopt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if showingSettings {
                SettingsView(model: model)
            } else {
                if let item = model.confirming { confirmRow(item) }
                else if let failure = model.failure { failureRow(failure) }
                if showingAdopt { adoptList } else { list }
            }
        }
        .nkTab(horizontal: 18)
    }

    @ViewBuilder private var header: some View {
        if showingAdopt && !showingSettings { adoptHeader } else { mainHeader }
    }

    private var mainHeader: some View {
        HStack(spacing: 8) {
            Text(showingSettings ? "Settings" : "Updater").font(.system(size: 15, weight: .semibold))
            if !showingSettings {
                if !model.updates.isEmpty { NKChip("\(model.updates.count)") }
                subtitle.font(NK.Font.label).foregroundStyle(NK.Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !showingSettings {
                if model.checking != nil || model.updating != nil { ProgressView().controlSize(.mini) }
                if !model.oneClick.isEmpty && model.updating == nil {
                    Button("Update all (\(model.oneClick.count))") { model.updateAll() }
                        .buttonStyle(NKPillButtonStyle(.light)).fixedSize()
                        .help(model.updateAllHelp)
                }
                NKIconButton("shippingbox", help: "Adopt apps into Homebrew") { showingAdopt = true }
                    .overlay(alignment: .topTrailing) {
                        if !model.adoptable.isEmpty {
                            Text("\(model.adoptable.count)").font(.system(size: 8, weight: .bold)).foregroundStyle(.black)
                                .padding(.horizontal, 3).background(Capsule().fill(.white)).offset(x: 4, y: -3)
                        }
                    }
                NKIconButton("arrow.clockwise", help: "Check for updates") { model.check(byHand: true) }
            }
            NKIconButton(showingSettings ? "xmark" : "gearshape", help: showingSettings ? "Close settings" : "Settings") {
                showingSettings.toggle()
            }
        }
        .padding(.horizontal, 8)
    }

    private var adoptHeader: some View {
        HStack(spacing: 8) {
            NKIconButton("chevron.left", help: "Back to updates") { showingAdopt = false }
            Text("Adopt").font(.system(size: 15, weight: .semibold))
            if !model.adoptable.isEmpty { NKChip("\(model.adoptable.count)") }
            subtitle.font(NK.Font.label).foregroundStyle(NK.Palette.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if model.checking != nil || model.updating != nil { ProgressView().controlSize(.mini) }
            if model.updating == nil, model.adoptable.filter({ $0.method == .adopt }).count > 1 {
                Button("Adopt all") { model.adoptAll() }.buttonStyle(NKPillButtonStyle(.light)).fixedSize()
                    .help("Adopt every app that can be adopted without replacing it")
            }
            NKIconButton("arrow.clockwise", help: "Check every app for adoption") { model.checkForAdoption() }
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder private var subtitle: some View {
        if let status = model.status { Text(status) }
        else if let name = model.updating { Text("Updating \(name)…") }
        else if let checking = model.checking { Text(checking) }
        else if let date = model.report?.date {
            Text("Checked \(date, format: .relative(presentation: .named))")
        } else { Text("First check starts shortly") }
    }

    @ViewBuilder private var list: some View {
        if model.updates.isEmpty {
            VStack(spacing: 4) {
                Image(systemName: model.report == nil ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                    .font(.system(size: 20)).foregroundStyle(NK.Palette.secondary)
                Text(model.report == nil ? "Nothing checked yet" : "Everything is up to date").font(NK.Font.title)
                if let problem = model.report?.problems.first {
                    Text(problem).font(NK.Font.caption).foregroundStyle(NK.Palette.warning)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 3) {
                    ForEach(model.updates) { UpdateRow(update: $0, model: model) }
                    ForEach(model.report?.problems ?? [], id: \.self) {
                        Text($0).font(NK.Font.caption).foregroundStyle(NK.Palette.warning)
                    }
                }
            }
        }
    }

    private var adoptList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 3) {
                HStack(spacing: 6) {
                    Text(adoptSummary).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary).lineLimit(1)
                    Spacer(minLength: 4)
                    if model.selfUpdatingCount > 0 || model.rules.showSelfUpdating {
                        Toggle(isOn: Binding(get: { model.rules.showSelfUpdating }, set: { model.setShowSelfUpdating($0) })) {
                            Text("Apps that update themselves (\(model.selfUpdatingCount))").font(NK.Font.caption)
                                .foregroundStyle(NK.Palette.secondary)
                        }
                        .toggleStyle(.switch).controlSize(.mini).fixedSize()
                        .help("They already keep themselves current, so they're left out unless you want Homebrew to manage them too")
                    }
                }
                if model.adoptable.isEmpty {
                    VStack(spacing: 6) {
                        Text(model.report?.adoptable == nil ? "Check your apps to see which Homebrew can manage."
                                                            : "Nothing to adopt right now.")
                            .font(NK.Font.body).foregroundStyle(NK.Palette.secondary)
                        if model.checking == nil {
                            Button("Check apps") { model.checkForAdoption() }.buttonStyle(NKPillButtonStyle(.light)).fixedSize()
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 8)
                }
                ForEach(model.adoptable) { item in
                    AdoptRow(item: item, model: model)
                }
            }
        }
    }

    /// What the last check looked at, so it's clear every app was considered.
    private var adoptSummary: String {
        guard let report = model.report else { return "Not checked yet." }
        guard !model.settings.sources.homebrew else {
            var parts = ["Checked \(report.appCount) apps"]
            if let managed = report.managedByHomebrew { parts.append("\(managed) already in Homebrew") }
            return parts.joined(separator: " · ")
        }
        return "Homebrew is switched off in settings."
    }

    private func confirmRow(_ item: Adoptable) -> some View {
        HStack(spacing: 6) {
            Text("Replace \(item.name) with Homebrew's \(item.latest)? Your data stays, and the old copy is kept for a week.")
                .font(NK.Font.label).lineLimit(2)
            Spacer(minLength: 4)
            Button("Replace") { model.confirmReplace() }.buttonStyle(NKPillButtonStyle(.light)).fixedSize()
            Button("Cancel") { model.cancelReplace() }.buttonStyle(NKPillButtonStyle()).fixedSize()
        }
        .nkCard(padding: 6, highlighted: true)
    }

    private func failureRow(_ failure: Failure) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(NK.Palette.warning).font(.system(size: 10))
            Text("\(failure.update.name): \(failure.message)").font(NK.Font.caption).lineLimit(1).help(failure.message)
            Spacer(minLength: 4)
            if !failure.command.isEmpty {
                Button("Copy command") { model.copyFailedCommand() }.buttonStyle(NKPillButtonStyle()).fixedSize()
                    .help(failure.command)
            }
            NKIconButton("xmark", help: "Dismiss", size: 18) { model.dismissFailure() }
        }
    }
}

private struct UpdateRow: View {
    let update: Update
    @ObservedObject var model: UpdaterModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let path = update.appPath {
                    Image(nsImage: model.icon(for: path)).resizable()
                } else {
                    Image(systemName: update.source == .npm ? "shippingbox" : "mug")
                        .font(.system(size: 11)).foregroundStyle(NK.Palette.secondary)
                }
            }
            .frame(width: 20, height: 20)
            Text(update.name).font(NK.Font.title).lineLimit(1)
            if update.critical {
                Image(systemName: "exclamationmark.shield.fill").font(.system(size: 10)).foregroundStyle(NK.Palette.danger)
                    .help("The developer marked this update as important")
            }
            if update.isBeta {
                NKChip("Beta", tone: .purple).fixedSize().help("A test release, shown because betas are on for this app")
            }
            Spacer(minLength: 6)
            Text("\(update.installed) → \(update.latest)")
                .font(NK.Font.caption.monospacedDigit()).foregroundStyle(NK.Palette.secondary).lineLimit(1)
            Text(update.source.label).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary).frame(width: 66, alignment: .leading)
            RowMenu(visible: hovering, help: "Snooze, skip and more") { UpdateActions(update: update, model: model) }
            Group {
                if model.queued.contains(update.id) {
                    Text(model.updating == update.name ? "Updating…" : "Waiting").font(NK.Font.caption)
                        .foregroundStyle(NK.Palette.secondary)
                } else if case .openURL = update.action, let offer = model.offer(for: update), offer.method == .replace {
                    Button("Brew update") { model.adopt(offer) }.buttonStyle(NKPillButtonStyle()).fixedSize()
                        .help("Install \(offer.latest) with Homebrew instead of downloading it")
                } else {
                    Button(update.action.title) { model.perform(update) }.buttonStyle(NKPillButtonStyle()).fixedSize()
                        .help(model.actionHelp(update))
                }
            }
            .frame(width: 92, alignment: .trailing)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { UpdateActions(update: update, model: model) }
    }
}

/// Everything you can do with one update, in its ⋯ menu and its right-click menu alike.
private struct UpdateActions: View {
    let update: Update
    @ObservedObject var model: UpdaterModel

    var body: some View {
        if let notes = update.notes { Button("Release notes") { model.openNotes(notes) } }
        if let offer = model.offer(for: update) {
            Button(offer.method == .adopt ? "Adopt into Homebrew" : "Update with Homebrew") { model.adopt(offer) }
        }
        if update.notes != nil || model.offer(for: update) != nil { Divider() }
        Menu("Snooze") {
            ForEach(Snooze.allCases, id: \.self) { length in
                Button("For \(length.title)") { model.snooze(update, length) }
            }
        }
        Button("Skip \(update.latest)") { model.skip(update) }
        Button("Never update \(update.name)") { model.ignore(update) }
        if model.canChooseBetas(update) {
            Divider()
            if Version.isPrerelease(update.installed) {
                Button("Betas included: you're on one") {}.disabled(true)
            } else {
                Button(model.betasOn(update) ? "Stop including betas" : "Include betas") { model.toggleBetas(update) }
            }
        }
    }
}

private struct AdoptRow: View {
    let item: Adoptable
    @ObservedObject var model: UpdaterModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: model.icon(for: item.path)).resizable().frame(width: 20, height: 20)
            Text(item.name).font(NK.Font.title).lineLimit(1)
            if item.updatesItself == true {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 9)).foregroundStyle(NK.Palette.tertiary)
                    .help("Updates itself")
            }
            Spacer(minLength: 6)
            Text(item.method == .adopt ? item.installed : "\(item.installed) → \(item.latest)")
                .font(NK.Font.caption.monospacedDigit()).foregroundStyle(NK.Palette.secondary).lineLimit(1)
            RowMenu(visible: hovering, help: "Keep out of Homebrew") { actions }
            Group {
                if model.queued.contains(item.path) {
                    Text("Working…").font(NK.Font.caption).foregroundStyle(NK.Palette.secondary)
                } else {
                    Button(item.asUpdate.action.title) { model.adopt(item) }
                        .buttonStyle(NKPillButtonStyle()).fixedSize()
                        .help(item.method == .adopt ? "Homebrew takes it over; the app isn't changed"
                                                    : "Replace with Homebrew's newer copy; your data stays")
                }
            }
            .frame(width: 92, alignment: .trailing)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Never adopt \(item.name)") { model.neverAdopt(item) }
    }
}

/// The ⋯ button, which shows when the row is under the pointer and keeps its place otherwise so nothing shifts.
private struct RowMenu<Content: View>: View {
    let visible: Bool
    let help: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu { content() } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(NK.Palette.secondary)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .opacity(visible ? 1 : 0)
        .help(help)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: UpdaterModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Check every").font(NK.Font.body)
                    Spacer(minLength: 0)
                    ForEach(Schedule.choices, id: \.self) { hours in
                        Button("\(hours)h") { model.change { $0.everyHours = hours } }
                            .buttonStyle(NKPillButtonStyle(model.settings.everyHours == hours ? .light : .secondary)).fixedSize()
                    }
                }
                toggle("Live activities in the closed Notch", \.activities.enabled)
                if model.settings.activities.enabled {
                    toggle("    When new updates are found", \.activities.newUpdates)
                    toggle("    While something is updating", \.activities.progress)
                }
                NKSectionHeader("Look in") { EmptyView() }
                toggle("Homebrew formulae and casks", \.sources.homebrew)
                toggle("Global npm packages", \.sources.npm)
                toggle("App Store apps", \.sources.appStore)
                toggle("Apps' own feeds and the web", \.sources.online)
                hiddenSection
                BetasSection(model: model)
                neverAdoptSection
                SourcesSection(model: model)
            }
        }
    }

    @ViewBuilder private var hiddenSection: some View {
        let counts = model.choices.counts()
        let total = counts.never + counts.skipped + counts.snoozed
        if total > 0 {
            NKSectionHeader("Hidden updates") { EmptyView() }
            HStack {
                Text(hiddenSummary(counts)).font(NK.Font.body)
                Spacer(minLength: 0)
                Button("Show again") { model.restoreHidden() }.buttonStyle(NKPillButtonStyle()).fixedSize()
            }
        }
    }

    private func hiddenSummary(_ counts: (never: Int, skipped: Int, snoozed: Int)) -> String {
        var parts: [String] = []
        if counts.snoozed > 0 { parts.append("\(counts.snoozed) snoozed") }
        if counts.skipped > 0 { parts.append("\(counts.skipped) skipped") }
        if counts.never > 0 { parts.append("\(counts.never) never") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var neverAdoptSection: some View {
        NKSectionHeader("Never adopt") { EmptyView() }
        ForEach(model.rules.neverAdopt.sorted(), id: \.self) { key in
            HStack {
                Text(model.appName(key)).font(NK.Font.body).lineLimit(1)
                Spacer(minLength: 0)
                Button("Allow") { model.allowAdopt(key) }.buttonStyle(NKPillButtonStyle()).fixedSize()
                    .help("Offer it on the Adopt page again")
            }
        }
        Text("Always kept out: " + AdoptPolicy.exceptions.map(\.name).joined(separator: ", ") + ".")
            .font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary).fixedSize(horizontal: false, vertical: true)
            .help(AdoptPolicy.exceptions.map { "\($0.name): \($0.reason)" }.joined(separator: "\n"))
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<UpdaterSettings, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: key] }, set: { on in model.change { $0[keyPath: key] = on } })) {
            Text(title).font(NK.Font.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini)
    }
}

/// Apps whose betas you want, and a menu of the apps that have feeds to add one.
private struct BetasSection: View {
    @ObservedObject var model: UpdaterModel

    var body: some View {
        let feedApps = model.report?.feedApps ?? []
        let chosen = model.rules.betas.sorted { model.appName($0).localizedCaseInsensitiveCompare(model.appName($1)) == .orderedAscending }
        let addable = feedApps.filter { !model.rules.betas.contains($0.bundleID) }
        NKSectionHeader("Betas") {
            if !addable.isEmpty {
                Menu {
                    ForEach(addable) { app in
                        Button(app.name) { model.setBetas(app.bundleID, path: app.path, name: app.name, on: true) }
                    }
                } label: {
                    Text("Add app").font(NK.Font.caption)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Hear about test releases of an app with its own update feed")
            }
        }
        if chosen.isEmpty {
            Text(feedApps.isEmpty && model.report?.feedApps == nil
                 ? "Check for updates once to list the apps that offer betas."
                 : "Only finished releases, except for apps already on a beta.")
                .font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary)
        }
        ForEach(chosen, id: \.self) { id in
            HStack {
                Text(model.appName(id)).font(NK.Font.body).lineLimit(1)
                Spacer(minLength: 0)
                Button("Stop") {
                    let path = feedApps.first { $0.bundleID == id }?.path
                    model.setBetas(id, path: path, name: model.appName(id), on: false)
                }
                .buttonStyle(NKPillButtonStyle()).fixedSize()
            }
        }
    }
}

/// Sources you added, and the apps Updater knows nothing about, each of which can be given one.
private struct SourcesSection: View {
    @ObservedObject var model: UpdaterModel
    @State private var editing: String?
    @State private var text = ""

    var body: some View {
        let added = model.rules.sources.sorted { model.appName($0.key).localizedCaseInsensitiveCompare(model.appName($1.key)) == .orderedAscending }
        if !added.isEmpty {
            NKSectionHeader("Added sources") { EmptyView() }
            ForEach(added, id: \.key) { id, source in
                HStack(spacing: 6) {
                    Text(model.appName(id)).font(NK.Font.body).lineLimit(1)
                    Text("\(source.kind): \(source.summary)").font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    NKIconButton("xmark", help: "Remove this source", size: 18) { model.removeSource(id) }
                }
            }
        }
        if let unknown = model.report?.unknownApps, !unknown.isEmpty {
            NKSectionHeader("No update information (\(unknown.count))") { EmptyView() }
            Text("Add a source: a Sparkle feed address, a GitHub repository (owner/repo), or a Homebrew cask name.")
                .font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary).fixedSize(horizontal: false, vertical: true)
            ForEach(unknown) { app in row(app) }
        } else if let names = model.report?.unknown, !names.isEmpty {
            // A list saved by an older version: names only, until the next check.
            NKSectionHeader("No update information (\(names.count))") { EmptyView() }
            Text(names.joined(separator: ", ")).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func row(_ app: AppRef) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(nsImage: model.icon(for: app.path)).resizable().frame(width: 16, height: 16)
                Text(app.name).font(NK.Font.body).lineLimit(1)
                Spacer(minLength: 0)
                if editing != app.path {
                    Button("Add source") { editing = app.path; text = ""; model.clearSourceMessage() }
                        .buttonStyle(NKPillButtonStyle()).fixedSize()
                }
            }
            if editing == app.path {
                HStack(spacing: 6) {
                    TextField("https://…/appcast.xml, owner/repo or cask", text: $text)
                        .textFieldStyle(.plain).font(NK.Font.body)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(NK.Palette.surface))
                        .onSubmit { model.addSource(text, for: app) }
                    if model.testingSource == app.path {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button("Add") { model.addSource(text, for: app) }.buttonStyle(NKPillButtonStyle(.light)).fixedSize()
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Button("Cancel") { editing = nil; model.clearSourceMessage() }.buttonStyle(NKPillButtonStyle()).fixedSize()
                }
            }
            if let message = model.sourceMessage, message.path == app.path {
                Text(message.text).font(NK.Font.caption)
                    .foregroundStyle(message.ok ? NK.Palette.success : NK.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
