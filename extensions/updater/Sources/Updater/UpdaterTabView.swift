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
                if model.oneClick.count > 1 && model.updating == nil {
                    Button("Update \(model.oneClick.count)") { model.updateAll() }
                        .buttonStyle(NKPillButtonStyle(.light)).fixedSize()
                        .help("Update everything from Homebrew and npm")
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
                Text(adoptSummary).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                    HStack(spacing: 8) {
                        Image(nsImage: model.icon(for: item.path)).resizable().frame(width: 20, height: 20)
                        Text(item.name).font(NK.Font.title).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(item.method == .adopt ? item.installed : "\(item.installed) → \(item.latest)")
                            .font(NK.Font.caption.monospacedDigit()).foregroundStyle(NK.Palette.secondary).lineLimit(1)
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
            if let adoptable = report.adoptable { parts.append("\(adoptable.count) can be adopted") }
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
            Spacer(minLength: 6)
            Text("\(update.installed) → \(update.latest)")
                .font(NK.Font.caption.monospacedDigit()).foregroundStyle(NK.Palette.secondary).lineLimit(1)
            Text(update.source.label).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary).frame(width: 66, alignment: .leading)
            Group {
                if model.queued.contains(update.id) {
                    Text(model.updating == update.name ? "Updating…" : "Waiting").font(NK.Font.caption)
                        .foregroundStyle(NK.Palette.secondary)
                } else if case .openURL = update.action, let offer = model.offer(for: update), offer.method == .replace {
                    Button("Brew update") { model.adopt(offer) }.buttonStyle(NKPillButtonStyle()).fixedSize()
                        .help("Install \(offer.latest) with Homebrew instead of downloading it")
                } else {
                    Button(update.action.title) { model.perform(update) }.buttonStyle(NKPillButtonStyle()).fixedSize()
                }
            }
            .frame(width: 92, alignment: .trailing)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .contextMenu {
            if let notes = update.notes { Button("Release notes") { model.openNotes(notes) } }
            if let offer = model.offer(for: update) {
                Button(offer.method == .adopt ? "Adopt into Homebrew" : "Update with Homebrew") { model.adopt(offer) }
            }
            Button("Skip \(update.latest)") { model.skip(update) }
            Button("Never update \(update.name)") { model.ignore(update) }
        }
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
                toggle("Homebrew formulae and casks", \.sources.homebrew)
                toggle("Global npm packages", \.sources.npm)
                toggle("App Store apps", \.sources.appStore)
                toggle("Apps' own feeds and the web", \.sources.online)
                let hidden = model.choices.ignored.count + model.choices.skipped.count
                if hidden > 0 {
                    HStack {
                        Text("\(hidden) hidden update\(hidden == 1 ? "" : "s")").font(NK.Font.body)
                        Spacer(minLength: 0)
                        Button("Show again") { model.restoreHidden() }.buttonStyle(NKPillButtonStyle()).fixedSize()
                    }
                }
                if let unknown = model.report?.unknown, !unknown.isEmpty {
                    NKSectionHeader("No update information (\(unknown.count))")
                    Text(unknown.joined(separator: ", ")).font(NK.Font.caption).foregroundStyle(NK.Palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<UpdaterSettings, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: key] }, set: { on in model.change { $0[keyPath: key] = on } })) {
            Text(title).font(NK.Font.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini)
    }
}
