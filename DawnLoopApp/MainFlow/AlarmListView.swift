import SwiftUI
import SwiftData

@MainActor
@Observable
final class AlarmListStore {
    let environment: AppEnvironment

    var items: [AlarmListItem] = []
    var isLoading = false
    var alertMessage: String?
    var editorError: String?
    var showingEditor = false
    var isSavingEditor = false
    var isResettingHomeKit = false
    var showingResetConfirmation = false
    var showingOnboardingResetConfirmation = false
    var saveProgress: Double = 0
    var saveProgressMessage = "Saving alarm..."
    var isValidating = false
    var editorState = AlarmEditorState()
    var editingAlarmID: UUID?
    var pendingDeleteItem: AlarmListItem?
    var busyAlarmID: UUID?
    private var isOpeningEditor = false
    var isBusy: Bool { busyAlarmID != nil || isResettingHomeKit || isSavingEditor || isOpeningEditor }
    private var refreshID: UUID?
    private var solarCoordinate: SolarCoordinate?
    var activeHomeName: String?
    var activeHomeIdentifier: String?
    var configuredLightCount = 0
    var isHomeConfigured = false
    @ObservationIgnored private var validationTask: Task<Void, Never>?
    @ObservationIgnored private var validationRunID: UUID?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    deinit {
        validationTask?.cancel()
    }

    func refresh() async {
        let runID = UUID()
        await cancelBackgroundValidation(nextRefreshID: runID)
        guard refreshID == runID else { return }
        isLoading = items.isEmpty
        defer {
            if refreshID == runID { isLoading = false }
        }

        let activeHomeResult = await environment.homeSelectionService.activeHome()
        guard refreshID == runID else { return }
        switch activeHomeResult {
        case .success(let home):
            activeHomeName = home.name
            activeHomeIdentifier = home.id
            isHomeConfigured = true
        case .notFound, .noSelection:
            activeHomeName = nil
            activeHomeIdentifier = nil
            isHomeConfigured = false
        case .error:
            activeHomeName = nil
            activeHomeIdentifier = nil
            isHomeConfigured = false
        }

        let lights: [AccessoryViewModel]
        if let activeHomeIdentifier {
            lights = await availableAccessories(for: activeHomeIdentifier)
        } else {
            lights = []
        }
        guard refreshID == runID else { return }
        configuredLightCount = lights.filter(\.isSelected).count

        // Show every alarm, not just the active home's - an alarm scoped to another
        // home still has live HomeKit automations, and hiding it here would leave it
        // firing with no way to manage or delete it.
        let alarms = await environment.alarmRepository.fetchAllAlarms()
        var schedulesByAlarmId: [UUID: WeekdaySchedule] = [:]
        var loadedItems: [AlarmListItem] = []
        loadedItems.reserveCapacity(alarms.count)

        for alarm in alarms {
            let scheduleRecord = await environment.alarmRepository.fetchSchedule(for: alarm.id)
            let schedule = scheduleRecord?.weekdaySchedule ?? .never
            schedulesByAlarmId[alarm.id] = schedule

            let validation = await storedValidationSummary(for: alarm)
            loadedItems.append(await listItem(for: alarm, schedule: schedule, validation: validation))
        }

        guard refreshID == runID else { return }
        items = sortedItems(loadedItems)
        validateItemsInBackground(
            alarms: alarms,
            schedulesByAlarmId: schedulesByAlarmId
        )
    }

    private func validateItemsInBackground(
        alarms: [WakeAlarm],
        schedulesByAlarmId: [UUID: WeekdaySchedule]
    ) {
        guard !alarms.isEmpty else {
            isValidating = false
            validationRunID = nil
            return
        }

        let runID = UUID()
        validationRunID = runID
        isValidating = true
        validationTask = Task { [weak self] in
            guard let self else { return }
            if alarms.contains(where: { $0.isEnabled && $0.isSolarBased }) {
                let coordinate = await environment.currentLocationService.currentCoordinateIfAuthorized()
                guard self.validationRunID == runID else { return }
                self.solarCoordinate = coordinate
            }

            for alarm in alarms {
                guard !Task.isCancelled, self.validationRunID == runID else {
                    return
                }

                // Skip alarms deleted since this run started so validation doesn't
                // re-persist records for them.
                guard let currentAlarm = await self.environment.alarmRepository.fetchAlarm(byId: alarm.id) else {
                    continue
                }

                let schedule = schedulesByAlarmId[alarm.id] ?? .never
                let validation = await self.environment.automationRepairService.validateAlarm(
                    currentAlarm,
                    schedule: schedule
                )

                // Re-check after the await: a refresh or delete may have superseded this run.
                guard !Task.isCancelled, self.validationRunID == runID else {
                    return
                }

                // Validation can change the alarm itself (e.g. a finished one-time
                // alarm turns itself off), so re-fetch before updating the row.
                let displayAlarm = await self.environment.alarmRepository.fetchAlarm(byId: alarm.id) ?? currentAlarm
                let item = await self.listItem(for: displayAlarm, schedule: schedule, validation: validation)
                guard !Task.isCancelled, self.validationRunID == runID else { return }
                self.replaceItem(item)
            }

            guard self.validationRunID == runID else { return }
            self.validationRunID = nil
            self.isValidating = false
        }
    }

    private func cancelBackgroundValidation(nextRefreshID: UUID? = nil) async {
        refreshID = nextRefreshID
        validationTask?.cancel()
        validationRunID = nil
        isValidating = false
        // A fired one-shot may already be removing HomeKit objects. Cancellation
        // cannot stop those callbacks, so wait before reusing any bindings.
        await validationTask?.value
    }

    private func listItem(
        for alarm: WakeAlarm,
        schedule: WeekdaySchedule,
        validation: ValidationStateSummary
    ) async -> AlarmListItem {
        let date = nextRunDate(for: alarm, schedule: schedule, coordinate: solarCoordinate)
        let steps: [WakeAlarmStep]
        if !alarm.isEnabled || validation.state != .valid {
            steps = []
        } else if alarm.timeReference == .clock && !schedule.isRepeating {
            steps = await environment.automationBindingService.scheduledClockSteps(for: alarm.id)
        } else {
            steps = WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount, wakeTime: date)
        }
        return AlarmListItem(
            alarm: alarm, schedule: schedule, validation: validation, nextRunDate: date, steps: steps
        )
    }

    private func replaceItem(_ updatedItem: AlarmListItem) {
        // Only update rows that still exist - re-adding a missing row would
        // resurrect an alarm the user deleted while validation was running.
        guard let index = items.firstIndex(where: { $0.id == updatedItem.id }) else {
            return
        }

        items[index] = updatedItem
        items = sortedItems(items)
    }

    private func sortedItems(_ loadedItems: [AlarmListItem]) -> [AlarmListItem] {
        loadedItems.sorted { lhs, rhs in
            (lhs.nextRunDate ?? .distantFuture) < (rhs.nextRunDate ?? .distantFuture)
        }
    }

    private func nextRunDate(
        for alarm: WakeAlarm,
        schedule: WeekdaySchedule,
        coordinate: SolarCoordinate?
    ) -> Date? {
        guard alarm.isEnabled else { return nil }
        return WakeAlarmSchedule(alarmId: alarm.id, weekdaySchedule: schedule).nextOccurrence(
            alarm: alarm,
            coordinate: coordinate
        )
    }

    private func storedValidationSummary(for alarm: WakeAlarm) async -> ValidationStateSummary {
        if let record = await environment.alarmRepository.fetchValidationState(for: alarm.id) {
            return record.toSummary()
        }

        return ValidationStateSummary(
            state: alarm.isEnabled ? .needsSync : .valid,
            message: alarm.isEnabled ? "Home automation needs a check." : "Alarm is disabled.",
            requiresUserAction: false,
            lastUpdated: nil
        )
    }

    var nextAlarm: AlarmListItem? {
        items.first { $0.alarm.isEnabled && $0.validation.state == .valid }
    }

    func startSetupFlow() {
        Task {
            guard !isBusy else { return }
            let runID = UUID()
            await cancelBackgroundValidation(nextRefreshID: runID)
            guard refreshID == runID else { return }
            environment.homeAccessState.readiness = .unknown
            environment.onboardingState.startHomeAccessFlow()
        }
    }

    func startCreate() async {
        guard !isBusy, !showingEditor else { return }
        isOpeningEditor = true
        defer { isOpeningEditor = false }
        guard let homeIdentifier = activeHomeIdentifier else {
            alertMessage = "Choose an Apple Home before creating an alarm."
            return
        }

        editorState.reset()
        editorState.availableAccessories = await availableAccessories(for: homeIdentifier)
        editorState.selectedAccessoryIds = Set(editorState.availableAccessories.filter(\.isSelected).map(\.homeKitIdentifier))
        editorState.regeneratePreview()
        editingAlarmID = nil
        showingEditor = true
    }

    func edit(_ item: AlarmListItem) async {
        guard !isBusy, !showingEditor else { return }
        isOpeningEditor = true
        defer { isOpeningEditor = false }
        guard let homeIdentifier = item.alarm.homeIdentifier ?? activeHomeIdentifier else {
            alertMessage = "The Apple Home for this alarm is unavailable."
            return
        }

        editorState.reset()
        editorState.load(
            alarm: item.alarm,
            availableAccessories: await availableAccessories(for: homeIdentifier),
            schedule: item.schedule
        )
        editorState.regeneratePreview()
        editingAlarmID = item.id
        showingEditor = true
    }

    func saveEditor() async {
        guard !isBusy else {
            return
        }

        guard let homeIdentifier = saveHomeIdentifier else {
            editorError = "Choose an Apple Home before saving this alarm."
            return
        }

        guard let alarm = editorState.createAlarm() else {
            return
        }

        isSavingEditor = true
        await cancelBackgroundValidation()

        if alarm.isSolarBased {
            environment.currentLocationService.requestAuthorizationIfNeeded()
        }

        alarm.homeIdentifier = homeIdentifier
        saveProgress = 0.05
        saveProgressMessage = "Saving alarm details"
        defer {
            isSavingEditor = false
            saveProgress = 0
            saveProgressMessage = "Saving alarm..."
        }

        do {
            let initialState: AlarmValidationState = alarm.isEnabled ? .needsSync : .valid
            try await environment.alarmRepository.saveAlarm(
                alarm,
                schedule: editorState.repeatSchedule,
                validationState: initialState
            )
            saveProgress = 0.2
            saveProgressMessage = alarm.isEnabled
                ? "Preparing HomeKit automations"
                : "Removing disabled automations"

            var syncFailureMessage: String?

            do {
                if alarm.isEnabled {
                    try await environment.automationGenerationService.syncAlarm(
                        alarm,
                        schedule: editorState.repeatSchedule,
                        progress: { [weak self] progress in
                            guard let self else { return }
                            self.saveProgress = 0.2 + (progress.fractionCompleted * 0.75)
                            self.saveProgressMessage = progress.message
                        }
                    )
                } else {
                    try await environment.automationGenerationService.removeAutomations(
                        for: alarm,
                        markDisabled: true
                    )
                    saveProgress = 0.95
                    saveProgressMessage = "Finishing up"
                }
            } catch {
                syncFailureMessage = alarm.isEnabled
                    ? "Alarm saved. Check Apple Home and repair the alarm before relying on it."
                    : AutomationGenerationError.cleanupIncomplete.localizedDescription
            }

            saveProgress = 1
            saveProgressMessage = "Done"
            showingEditor = false
            await refresh()
            if let syncFailureMessage {
                alertMessage = syncFailureMessage
            }
        } catch {
            editorError = error.localizedDescription
        }
    }

    func cancelEditing() {
        showingEditor = false
        editorState.reset()
    }

    func toggleEnabled(_ item: AlarmListItem) async {
        // A second tap mid-toggle would interleave HomeKit sync and removal
        // for the same alarm; ignore taps until the in-flight toggle finishes.
        guard !isBusy else { return }
        busyAlarmID = item.id
        defer { busyAlarmID = nil }

        // Honor the button the user tapped even if cleanup just turned the alarm off.
        let shouldEnable = !item.alarm.isEnabled
        await cancelBackgroundValidation()

        guard let alarm = await environment.alarmRepository.fetchAlarm(byId: item.id) else {
            return
        }

        do {
            try await environment.alarmRepository.setAlarmEnabled(alarm, enabled: shouldEnable)
            let updated = await environment.alarmRepository.fetchAlarm(byId: item.id) ?? alarm
            let schedule = await environment.alarmRepository.fetchSchedule(for: item.id)
            let scheduleValue = schedule?.weekdaySchedule
            if updated.isEnabled {
                try await environment.automationGenerationService.syncAlarm(updated, schedule: scheduleValue)
            } else {
                try await environment.automationGenerationService.removeAutomations(
                    for: updated,
                    markDisabled: true
                )
            }

            await refresh()
        } catch {
            alertMessage = error.localizedDescription
            await refresh()
        }
    }

    func duplicate(_ item: AlarmListItem) async {
        guard !isBusy else { return }
        busyAlarmID = item.id
        defer { busyAlarmID = nil }
        guard let alarm = await environment.alarmRepository.fetchAlarm(byId: item.id) else {
            return
        }

        do {
            let duplicate = try await environment.alarmRepository.duplicateAlarm(alarm)
            try await environment.alarmRepository.updateValidationState(
                for: duplicate.id,
                state: .valid,
                message: "Duplicated alarms start disabled until you enable them.",
                requiresUserAction: false
            )
            await refresh()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func delete(_ item: AlarmListItem) async {
        guard !isBusy else { return }
        busyAlarmID = item.id
        defer { busyAlarmID = nil }
        await cancelBackgroundValidation()
        do {
            if let alarm = await environment.alarmRepository.fetchAlarm(byId: item.id) {
                try await environment.alarmRepository.setAlarmEnabled(alarm, enabled: false)
                try await environment.automationGenerationService.removeAutomations(for: alarm)
            }
            try await environment.alarmRepository.deleteAlarm(byId: item.id)
        } catch {
            alertMessage = "Couldn’t finish deleting this alarm. Some lights may still turn on. Check Apple Home and try deleting it again."
        }
        await refresh()
    }

    func repair(_ item: AlarmListItem) async {
        guard !isBusy else { return }
        busyAlarmID = item.id
        defer { busyAlarmID = nil }
        await cancelBackgroundValidation()
        guard let alarm = await environment.alarmRepository.fetchAlarm(byId: item.id) else {
            return
        }

        do {
            let schedule = await environment.alarmRepository.fetchSchedule(for: item.id)
            _ = try await environment.automationRepairService.repairAlarm(
                alarm,
                schedule: schedule?.weekdaySchedule
            )
        } catch {
            alertMessage = "Apple Home couldn’t finish the repair. Check your home hub and try again."
        }
        await refresh()
    }

    func resetHomeKitArtifacts() async {
        guard !isBusy else {
            return
        }

        isResettingHomeKit = true
        await cancelBackgroundValidation()
        defer { isResettingHomeKit = false }

        do {
            let summary = try await environment.automationGenerationService.resetDawnLoopArtifacts()
            await refresh()
            func count(_ value: Int, _ noun: String) -> String {
                "\(value) \(noun)\(value == 1 ? "" : "s")"
            }
            let triggers = count(summary.triggersRemoved, "trigger")
            let scenes = count(summary.actionSetsRemoved, "scene")
            let homes = count(summary.homesVisited, "home")
            let bindings = count(summary.bindingsCleared, "local binding")
            var message = "Removed \(triggers) and \(scenes) from \(homes). Cleared \(bindings)."
            if summary.bindingsRetained > 0 {
                message += " Alarms in unavailable homes may still run. Restore access and retry the reset."
            }
            alertMessage = message
        } catch {
            alertMessage = "Some automations may still run. Check access to all your homes and retry."
            await refresh()
        }
    }

    private func availableAccessories(for homeIdentifier: String) async -> [AccessoryViewModel] {
        let context = ModelContext(environment.modelContainer)
        var descriptor = FetchDescriptor<AccessoryReference>()
        descriptor.predicate = #Predicate { $0.homeIdentifier == homeIdentifier }
        let references = (try? context.fetch(descriptor)) ?? []

        // Discovery caches the active home only. Always use the alarm's own
        // live lights, including newly added replacements for missing bulbs.
        let liveSnapshots = await environment.homeKitController.accessories(in: homeIdentifier)
        let selected = Set(references.filter(\.isSelected).map(\.homeKitIdentifier))
        return liveSnapshots.filter { $0.capability.supportsBrightness }
            .map { snapshot in
                return AccessoryViewModel(
                    id: snapshot.id,
                    homeKitIdentifier: snapshot.id,
                    name: snapshot.name,
                    roomName: snapshot.roomName,
                    capability: snapshot.capability,
                    isSelected: selected.contains(snapshot.id),
                    isReachable: snapshot.isReachable
                )
            }
            .sorted { $0.roomName == $1.roomName ? $0.name < $1.name : $0.roomName < $1.roomName }
    }

    private var saveHomeIdentifier: String? {
        guard let editingAlarmID else {
            return activeHomeIdentifier
        }

        return items.first(where: { $0.id == editingAlarmID })?.alarm.homeIdentifier ?? activeHomeIdentifier
    }
}

struct AlarmListItem: Identifiable {
    let alarm: WakeAlarm
    let schedule: WeekdaySchedule
    let validation: ValidationStateSummary
    let nextRunDate: Date?
    let steps: [WakeAlarmStep]

    var rampMinutes: Int {
        guard let first = steps.first, let last = steps.last else {
            return alarm.stepCount == 1 ? 0 : alarm.durationMinutes
        }
        return Int((last.timestamp.timeIntervalSince(first.timestamp) / 60).rounded())
    }

    var id: UUID { alarm.id }
}

struct AlarmListView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: AlarmListStore?
    @State private var scrollDistance: CGFloat = 0

    var body: some View {
        Group {
            if let store {
                content(store: store)
            } else {
                ProgressView("Loading alarms")
            }
        }
        .task {
            guard store == nil else { return }
            let configured = AlarmListStore(environment: environment)
            store = configured
            await configured.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, let store else { return }
            Task {
                guard !store.isBusy, !store.showingEditor else { return }
                await store.refresh()
            }
        }
    }

    private func content(store: AlarmListStore) -> some View {
        @Bindable var store = store

        return List {
            if store.isLoading {
                ProgressView("Loading alarms")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else {
                WakeSummary(store: store, scrollDistance: scrollDistance)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                if !store.items.isEmpty {
                    HStack {
                        Text("Alarms").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        if store.isValidating {
                            ProgressView().controlSize(.small)
                        }
                        Spacer()
                        if store.isHomeConfigured {
                            HomeLink(store: store)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 24, bottom: 4, trailing: 24))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    ForEach(store.items) { item in
                        AlarmRow(item: item, store: store)
                            .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 18))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    store.pendingDeleteItem = item
                                }
                                Button("Duplicate") {
                                    Task { await store.duplicate(item) }
                                }
                                .tint(.indigo)
                            }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(true, for: .top)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let distance = geometry.contentOffset.y + geometry.contentInsets.top
            return min(WakeSummary.minimumHeight, distance)
        } action: { _, distance in
            scrollDistance = distance
        }
        .overlay(alignment: .top) {
            // Blend the rows into the toolbar only after the wake heading collapses.
            VStack(spacing: 0) {
                Theme.Colors.canvas.frame(height: 1)
                    .background(Theme.Colors.canvas, ignoresSafeAreaEdges: .top)
                LinearGradient(colors: [Theme.Colors.canvas, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 32)
            }
            .opacity(min(1, max(0, (scrollDistance - 170) / 80)))
            .allowsHitTesting(false)
        }
        .background(Theme.Colors.canvas.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle("DawnLoop")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isHomeConfigured && !store.items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await store.startCreate() }
                    } label: {
                        Label("New Alarm", systemImage: "plus")
                    }
                    .accessibilityIdentifier("newAlarmButton")
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button("Home and Lights", systemImage: "house", action: store.startSetupFlow)
#if DEBUG
                    Button("Reset Onboarding") { store.showingOnboardingResetConfirmation = true }
#endif
                    Divider()
                    Button("Nuke HomeKit", systemImage: "trash", role: .destructive) {
                        store.showingResetConfirmation = true
                    }
                    .accessibilityIdentifier("nukeHomeKitButton")
                } label: {
                    Label("Home settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("homeSettings")
            }
        }
        .disabled(store.isBusy)
        .overlay {
            if store.isResettingHomeKit {
                ProgressView("Resetting HomeKit")
                    .padding(28)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            }
        }
        .sheet(isPresented: $store.showingEditor) {
            AlarmEditorView(
                state: store.editorState,
                isSaving: store.isSavingEditor,
                saveProgress: store.saveProgress,
                saveProgressMessage: store.saveProgressMessage,
                onSave: {
                    Task { await store.saveEditor() }
                },
                onCancel: {
                    store.cancelEditing()
                }
            )
            .alert("Couldn’t save alarm", isPresented: Binding(
                get: { store.editorError != nil },
                set: { if !$0 { store.editorError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(store.editorError ?? "")
            }
        }
        .refreshable {
            if !store.isBusy { await store.refresh() }
        }
        .alert("Delete Alarm?", isPresented: .init(
            get: { store.pendingDeleteItem != nil },
            set: { isPresented in
                if !isPresented {
                    store.pendingDeleteItem = nil
                }
            }
        )) {
            Button("Delete", role: .destructive) {
                if let item = store.pendingDeleteItem {
                    Task { await store.delete(item) }
                }
                store.pendingDeleteItem = nil
            }
            Button("Cancel", role: .cancel) {
                store.pendingDeleteItem = nil
            }
        } message: {
            Text("This removes the alarm and its HomeKit automations.")
        }
#if DEBUG
        .alert("Reset Onboarding?", isPresented: $store.showingOnboardingResetConfirmation) {
            Button("Reset", role: .destructive) {
                environment.onboardingState.resetOnboarding()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This sends the app back to the onboarding flow on the next screen refresh.")
        }
#endif
        .alert("Nuke DawnLoop HomeKit?", isPresented: $store.showingResetConfirmation) {
            Button("Nuke", role: .destructive) {
                Task { await store.resetHomeKitArtifacts() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes DawnLoop scenes and schedules across all your Apple Homes. Repair your saved alarms afterward to schedule them again.")
        }
        .alert("DawnLoop", isPresented: .init(
            get: { store.alertMessage != nil },
            set: { isPresented in
                if !isPresented {
                    store.alertMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {
                store.alertMessage = nil
            }
        } message: {
            Text(store.alertMessage ?? "")
        }
        .tint(Theme.Colors.primary)
    }
}

private struct HomeLink: View {
    let store: AlarmListStore

    var body: some View {
        Button(action: store.startSetupFlow) {
            HStack(spacing: 6) {
                Image(systemName: "house.fill")
                Text(store.activeHomeName ?? "Apple Home").lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2.bold())
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue("\(store.configuredLightCount) \(store.configuredLightCount == 1 ? "light" : "lights") selected")
        .accessibilityHint("Change home or lights")
    }
}

private struct WakeSummary: View {
    static let minimumHeight: CGFloat = 418
    let store: AlarmListStore
    let scrollDistance: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if !store.isHomeConfigured {
                emptyState(title: "Finish Home Setup", detail: "Choose the lights you’d like to wake up to.")
                PrimaryButton(title: "Choose Home and Lights", action: store.startSetupFlow)
                    .accessibilityIdentifier("chooseHomeAndLightsButton")
            } else if store.items.isEmpty {
                emptyState(title: "No Alarms Yet", detail: "Set a wake-up time and let your lights brighten gradually.")
                PrimaryButton(title: "Create Your First Alarm") {
                    Task { await store.startCreate() }
                }
                .accessibilityIdentifier("createFirstAlarmButton")
                HomeLink(store: store).padding(.top, 12)
            } else if let item = store.nextAlarm {
                VStack(spacing: 2) {
                    Text("NEXT WAKE-UP")
                        .font(.caption.weight(.semibold))
                        .tracking(2)
                        .foregroundStyle(.primary.opacity(0.76))
                    if let date = item.nextRunDate {
                        WakeTime(date: date, size: 88)
                        Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .font(.headline.weight(.medium))
                    } else {
                        Text(item.alarm.timeDisplayText)
                            .font(.system(.largeTitle, design: .rounded, weight: .medium))
                        Text(item.schedule.displayText)
                    }
                }
                .shadow(color: Theme.Colors.canvas.opacity(0.35), radius: 8, y: 3)
                .modifier(WakeHeadingScroll(distance: scrollDistance))
                Spacer(minLength: 154)
                RampSummary(item: item)
            } else {
                emptyState(
                    title: store.isValidating ? "Checking alarms" : "No wake-up scheduled",
                    detail: store.items.contains { $0.validation.isActionable }
                        ? "Check the alarms below." : "Turn on an alarm to schedule your next wake-up."
                )
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 26)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, minHeight: store.items.isEmpty ? 555 : Self.minimumHeight)
        .background {
            MorningSky()
                // Anchor the sky behind the toolbar, including during pull-down bounce.
                .padding(.top, -140 + scrollDistance)
                .padding(.bottom, -60)
                .opacity(min(1, (Self.minimumHeight - scrollDistance) / 180))
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: store.nextAlarm?.id)
    }

    private func emptyState(title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            Text(detail)
                .font(.body)
                .foregroundStyle(.primary.opacity(0.84))
                .lineSpacing(3)
                .frame(maxWidth: 285)
        }
        .multilineTextAlignment(.center)
        .modifier(WakeHeadingScroll(distance: scrollDistance))
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.bottom, 200)
    }
}

/// Let the list move faster than the heading, then fade the heading before
/// the brightness chart or alarm controls reach it.
private struct WakeHeadingScroll: ViewModifier {
    let distance: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let limit: CGFloat = reduceMotion ? 150 : 200
        let travel = min(max(0, distance), limit)
        content
            .scaleEffect(reduceMotion ? 1 : 1 - travel / 650, anchor: .top)
            .opacity(min(1, (limit - travel) / 50))
            .offset(y: travel * 0.88)
    }
}

private struct RampSummary: View {
    let item: AlarmListItem

    var body: some View {
        let alarm = item.alarm
        let steps = item.steps
        if steps.count > 1 {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "sun.horizon")
                        Text("First light")
                    }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.76))
                    if item.nextRunDate != nil, let start = steps.first?.timestamp {
                        Text(start, style: .time)
                    } else {
                        Text("\(item.rampMinutes) min early")
                    }
                }
                LightRamp(steps: steps)
                    .frame(height: 34)
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "sun.max.fill")
                        Text("Brightness")
                    }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.76))
                    Text("\(alarm.targetBrightness)%")
                }
            }
            .font(.system(.title3, design: .rounded, weight: .semibold))
            .accessibilityElement(children: .combine)
            .accessibilityHint("Gradually brightens over \(item.rampMinutes) minutes")
        } else if steps.count == 1 {
            Label("\(alarm.targetBrightness)% at wake-up", systemImage: "sun.max.fill")
                .font(.headline)
        }
    }
}

private struct AlarmRow: View {
    let item: AlarmListItem
    let store: AlarmListStore

    var body: some View {
        let alarm = item.alarm
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button {
                    Task { await store.edit(item) }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(alarm.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(alarm.isEnabled ? Theme.Colors.highlight : .secondary)
                        Text(alarm.timeDisplayText)
                            .font(.system(.largeTitle, design: .rounded, weight: .medium))
                            .foregroundStyle(alarm.isEnabled ? Color.primary : .secondary)
                        Text(item.schedule.displayText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("alarmRow-\(item.id)")
                .accessibilityHint("Edit alarm")

                if store.busyAlarmID == item.id {
                    ProgressView().frame(width: 56, height: 44)
                } else {
                    Button {
                        Task { await store.toggleEnabled(item) }
                    } label: {
                        Capsule()
                            .fill(alarm.isEnabled ? Theme.Colors.sunriseOrange : Color.primary.opacity(0.18))
                            .frame(width: 54, height: 32)
                            .overlay(alignment: alarm.isEnabled ? .trailing : .leading) {
                                Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.2), radius: 2)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(alarm.isEnabled ? "Disable alarm" : "Enable alarm")
                    .accessibilityIdentifier("toggle-\(item.id)")
                }
            }

            Divider()
            if item.validation.isActionable {
                VStack(alignment: .leading, spacing: 8) {
                    Label(item.validation.displayText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.highlight)
                        .font(.headline)
                    if let reason = item.validation.message {
                        Text(reason).foregroundStyle(.secondary)
                    }
                    if item.validation.state == .invalidAccessories {
                        Button("Change Lights") { Task { await store.edit(item) } }
                    } else {
                        Button(alarm.isEnabled ? "Repair" : "Retry Cleanup") {
                            Task { await store.repair(item) }
                        }
                    }
                }
                .font(.subheadline)
                .buttonStyle(.bordered)
                .tint(Theme.Colors.highlight)
            } else {
                HStack(spacing: 16) {
                    let count = alarm.selectedAccessoryIdentifiers.count
                    Label("\(count) \(count == 1 ? "light" : "lights")", systemImage: "lightbulb")
                    Label(item.rampMinutes == 0 ? "Instant" : "\(item.rampMinutes) min", systemImage: "sunrise")
                    Spacer(minLength: 0)
                    if alarm.isEnabled {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(item.validation.state == .valid ? Color.mint : Theme.Colors.highlight)
                                .frame(width: 6, height: 6)
                            Text(item.validation.displayText)
                        }
                    } else {
                        Text("Off")
                    }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(Theme.Colors.panel, in: RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).stroke(.primary.opacity(0.07), lineWidth: 1) }
        .accessibilityAction(named: "Duplicate") { Task { await store.duplicate(item) } }
        .accessibilityAction(named: "Delete") { store.pendingDeleteItem = item }
    }
}
