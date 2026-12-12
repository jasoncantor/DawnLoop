import Foundation
import HomeKit

struct HomeSnapshot: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let roomCount: Int
    let accessoryCount: Int
    let homeHubState: HMHomeHubState
}

struct AccessorySnapshot: Identifiable, Equatable, Sendable {
    let id: String
    let homeIdentifier: String
    let name: String
    let roomName: String
    let capability: AccessoryCapability
    let isReachable: Bool
}

enum HomeKitActionValue: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)

    var boxedValue: NSNumber {
        switch self {
        case .bool(let value):
            return NSNumber(value: value)
        case .int(let value):
            return NSNumber(value: value)
        case .double(let value):
            return NSNumber(value: value)
        }
    }
}

struct HomeKitActionRequest: Equatable, Sendable {
    let accessoryIdentifier: String
    let characteristicType: String
    let value: HomeKitActionValue
}

struct HomeKitMutationResult: Equatable, Sendable {
    let identifier: String
    let created: Bool
}

struct HomeKitNamespaceCleanupResult: Equatable, Sendable {
    let homesVisited: Int
    let triggersRemoved: Int
    let actionSetsRemoved: Int
}

enum HomeKitTriggerSchedule: Equatable, Sendable {
    /// `weekdays` are HomeKit recurrence weekdays (1 = Sunday ... 7 = Saturday).
    /// `nil` (or empty) means a one-shot trigger; otherwise one trigger repeats on every listed day.
    case calendar(fireDate: Date, weekdays: [Int]?)
    case significant(reference: AlarmTimeReference, offsetMinutes: Int, weekdays: [Int]?)

    var recurrenceWeekdays: [Int]? {
        switch self {
        case .calendar(_, let weekdays), .significant(_, _, let weekdays):
            guard let weekdays, !weekdays.isEmpty else {
                return nil
            }
            return weekdays
        }
    }
}

@MainActor
protocol HomeKitControllerProtocol: AnyObject {
    func authorizationStatus() -> HMHomeManagerAuthorizationStatus
    func ensureLoaded() async
    func homes() async -> [HomeSnapshot]
    func accessories(in homeIdentifier: String) async -> [AccessorySnapshot]
    func areSolarOneShotsDisabled(in homeIdentifier: String, triggerIDs: Set<String>) async -> Bool
    func matchesAutomation(
        in homeIdentifier: String, binding: AutomationBinding, expected: ExpectedAutomationBinding
    ) async -> Bool
    func upsertActionSet(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        requests: [HomeKitActionRequest]
    ) async throws -> HomeKitMutationResult
    func upsertScheduledTrigger(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        schedule: HomeKitTriggerSchedule,
        actionSetIdentifier: String,
        requiredOnAccessoryIdentifiers: [String],
        isEnabled: Bool
    ) async throws -> HomeKitMutationResult
    func deleteActionSet(homeIdentifier: String, identifier: String) async throws
    func deleteTrigger(homeIdentifier: String, identifier: String) async throws
    func removeObjects(prefixedBy prefix: String) async throws -> HomeKitNamespaceCleanupResult
}

@MainActor
final class HomeKitController: NSObject, HomeKitControllerProtocol {
    private let homeManager: HMHomeManager
    private var hasLoadedHomes = false
    private var loadContinuations: [CheckedContinuation<Void, Never>] = []

    init(homeManager: HMHomeManager = HMHomeManager()) {
        self.homeManager = homeManager
        super.init()
        self.homeManager.delegate = self

        if !homeManager.homes.isEmpty {
            hasLoadedHomes = true
        }
    }

    func authorizationStatus() -> HMHomeManagerAuthorizationStatus {
        homeManager.authorizationStatus
    }

    func ensureLoaded() async {
        if hasLoadedHomes {
            return
        }

        await withCheckedContinuation { continuation in
            loadContinuations.append(continuation)
        }
    }

    func homes() async -> [HomeSnapshot] {
        await ensureLoaded()

        return homeManager.homes.map {
            HomeSnapshot(
                id: $0.uniqueIdentifier.uuidString,
                name: $0.name,
                roomCount: $0.rooms.count,
                accessoryCount: $0.accessories.count,
                homeHubState: $0.homeHubState
            )
        }
    }

    func accessories(in homeIdentifier: String) async -> [AccessorySnapshot] {
        await ensureLoaded()

        guard let home = home(with: homeIdentifier) else {
            return []
        }

        var roomLookup: [String: String] = [:]
        for room in home.rooms {
            for accessory in room.accessories {
                roomLookup[accessory.uniqueIdentifier.uuidString] = room.name
            }
        }

        return home.accessories.map { accessory in
            let accessoryID = accessory.uniqueIdentifier.uuidString
            return AccessorySnapshot(
                id: accessoryID,
                homeIdentifier: homeIdentifier,
                name: accessory.name,
                roomName: roomLookup[accessoryID] ?? "",
                capability: AccessoryCapabilityDetector.detectCapability(for: accessory),
                isReachable: accessory.isReachable
            )
        }
    }

    func areSolarOneShotsDisabled(in homeIdentifier: String, triggerIDs: Set<String>) async -> Bool {
        await ensureLoaded()
        guard authorizationStatus().contains(.authorized), let home = home(with: homeIdentifier) else {
            return false
        }
        return !triggerIDs.isEmpty && triggerIDs.allSatisfy { id in
            guard let trigger = existingTrigger(with: id, in: home) as? HMEventTrigger else { return false }
            return trigger.executeOnce && !trigger.isEnabled && trigger.events.count == 1
                && trigger.events.first is HMSignificantTimeEvent
        }
    }

    func matchesAutomation(
        in homeIdentifier: String, binding: AutomationBinding, expected: ExpectedAutomationBinding
    ) async -> Bool {
        await ensureLoaded()
        guard let home = home(with: homeIdentifier),
              let triggerID = binding.triggerIdentifier,
              let trigger = existingTrigger(with: triggerID, in: home) as? HMEventTrigger,
              trigger.isEnabled, trigger.predicate == nil,
              trigger.executeOnce == !isRepeating(expected.triggerSchedule),
              matchesEvent(trigger.events, desired: event(for: expected.triggerSchedule)),
              matchesRecurrences(trigger.recurrences, desired: recurrences(for: expected.triggerSchedule)),
              trigger.actionSets.count == 1, let scene = trigger.actionSets.first,
              scene.uniqueIdentifier.uuidString == binding.actionSetIdentifier,
              let actions = try? writeActions(for: expected.actionRequests, in: home)
        else {
            return false
        }
        return matchesActions(scene, desired: actions)
    }

    private func matchesActions(_ scene: HMActionSet, desired: [HMAction]) -> Bool {
        guard scene.actions.count == desired.count else { return false }
        return desired.allSatisfy { action in
            guard let write = action as? HMCharacteristicWriteAction<NSNumber> else { return false }
            return scene.actions.contains { existing in
                guard let current = existing as? HMCharacteristicWriteAction<NSNumber> else { return false }
                return current.characteristic.uniqueIdentifier == write.characteristic.uniqueIdentifier
                    && current.targetValue == write.targetValue
            }
        }
    }

    func upsertActionSet(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        requests: [HomeKitActionRequest]
    ) async throws -> HomeKitMutationResult {
        await ensureLoaded()

        guard let home = home(with: homeIdentifier) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }

        // Build the replacement actions before touching the existing action set so a
        // failure here can't leave a previously working scene stripped of its actions.
        let actions = try writeActions(for: requests, in: home)
        guard !actions.isEmpty else {
            throw HomeKitControllerError.noWritableCharacteristics
        }

        let actionSet: HMActionSet
        let created: Bool

        if let identifier, let existing = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == identifier }) {
            actionSet = existing
            created = false
        } else if let existingByName = home.actionSets.first(where: { $0.name == name }) {
            // Adopt an orphaned scene with our deterministic name (left by a reinstall
            // or interrupted sync) - HomeKit enforces unique names, so creating a new
            // one would fail forever with a name collision.
            actionSet = existingByName
            created = false
        } else {
            actionSet = try await home.addActionSet(named: name)
            created = true
        }

        do {
            if actionSet.name != name {
                try await actionSet.updateName(name)
            }

            if !matchesActions(actionSet, desired: actions) {
                let previous = actionSet.actions
                do {
                    for action in previous {
                        try await actionSet.removeAction(action)
                    }
                    for action in actions {
                        try await actionSet.addAction(action)
                    }
                } catch {
                    if !created {
                        for action in actionSet.actions.subtracting(previous) {
                            try? await actionSet.removeAction(action)
                        }
                        for action in previous.subtracting(actionSet.actions) {
                            try? await actionSet.addAction(action)
                        }
                    }
                    throw error
                }
            }
        } catch {
            if created {
                try? await home.removeActionSet(actionSet)
            }
            throw error
        }

        return HomeKitMutationResult(
            identifier: actionSet.uniqueIdentifier.uuidString,
            created: created
        )
    }

    func upsertScheduledTrigger(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        schedule: HomeKitTriggerSchedule,
        actionSetIdentifier: String,
        requiredOnAccessoryIdentifiers: [String],
        isEnabled: Bool
    ) async throws -> HomeKitMutationResult {
        await ensureLoaded()

        guard let home = home(with: homeIdentifier) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }
        guard let actionSet = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == actionSetIdentifier }) else {
            throw HomeKitControllerError.actionSetNotFound(actionSetIdentifier)
        }

        let desiredEvent = event(for: schedule)
        let desiredRecurrences = recurrences(for: schedule)
        let desiredPredicate = try powerOnPredicate(
            home: home,
            requiredOnAccessoryIdentifiers: requiredOnAccessoryIdentifiers
        )
        if desiredPredicate != nil {
            DawnLoopLogger.automation.debug(
                "Scheduled trigger with power-on precondition for \(name, privacy: .public); accessories=\(requiredOnAccessoryIdentifiers.sorted(), privacy: .public)"
            )
        }
        let desiredExecuteOnce = !isRepeating(schedule)

        // Resolve by identifier first, then adopt any orphaned trigger carrying our
        // deterministic name so re-creation never collides on HomeKit name uniqueness.
        var existingTrigger: HMTrigger? = if let identifier {
            existingTrigger(with: identifier, in: home)
        } else {
            nil
        }
        if existingTrigger == nil {
            existingTrigger = home.triggers.first { $0.name == name }
        }
        let trigger: HMEventTrigger
        let created: Bool

        if let existingEventTrigger = existingTrigger as? HMEventTrigger {
            trigger = existingEventTrigger
            created = false
        } else {
            if let existingTrigger {
                try await home.removeTrigger(existingTrigger)
            }
            trigger = HMEventTrigger(
                name: name,
                events: [desiredEvent],
                end: nil,
                recurrences: desiredRecurrences,
                predicate: desiredPredicate
            )
            created = true
            try await home.addTrigger(trigger)
        }

        do {
            if trigger.name != name {
                try await trigger.updateName(name)
            }
            if !matchesEvent(trigger.events, desired: desiredEvent) {
                try await trigger.updateEvents([desiredEvent])
            }
            if !matchesRecurrences(trigger.recurrences, desired: desiredRecurrences) {
                try await trigger.updateRecurrences(desiredRecurrences)
            }
            if !matchesPredicate(trigger.predicate, desired: desiredPredicate) {
                try await updatePredicate(for: trigger, desired: desiredPredicate)
            }
            if trigger.executeOnce != desiredExecuteOnce {
                try await trigger.updateExecuteOnce(desiredExecuteOnce)
            }

            for existingActionSet in trigger.actionSets where existingActionSet.uniqueIdentifier.uuidString != actionSetIdentifier {
                try await trigger.removeActionSet(existingActionSet)
            }
            if !trigger.actionSets.contains(where: { $0.uniqueIdentifier.uuidString == actionSetIdentifier }) {
                try await trigger.addActionSet(actionSet)
            }

            if trigger.isEnabled != isEnabled {
                try await trigger.enable(isEnabled)
            }
        } catch {
            if created {
                try? await home.removeTrigger(trigger)
            }
            throw error
        }

        return HomeKitMutationResult(
            identifier: trigger.uniqueIdentifier.uuidString,
            created: created
        )
    }

    func deleteActionSet(homeIdentifier: String, identifier: String) async throws {
        await ensureLoaded()

        guard let home = home(with: homeIdentifier) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }
        guard let actionSet = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == identifier }) else {
            return
        }

        try await home.removeActionSet(actionSet)
    }

    func deleteTrigger(homeIdentifier: String, identifier: String) async throws {
        await ensureLoaded()

        guard let home = home(with: homeIdentifier) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }
        guard let trigger = existingTrigger(with: identifier, in: home) else {
            return
        }

        try await home.removeTrigger(trigger)
    }

    func removeObjects(prefixedBy prefix: String) async throws -> HomeKitNamespaceCleanupResult {
        await ensureLoaded()

        var removedTriggers = 0
        var removedActionSets = 0

        for home in homeManager.homes {
            let triggers = home.triggers.filter { $0.name.hasPrefix(prefix) }

            for trigger in triggers {
                try await home.removeTrigger(trigger)
                removedTriggers += 1
            }

            let actionSets = home.actionSets.filter { $0.name.hasPrefix(prefix) }
            for actionSet in actionSets {
                try await home.removeActionSet(actionSet)
                removedActionSets += 1
            }
        }

        return HomeKitNamespaceCleanupResult(
            homesVisited: homeManager.homes.count,
            triggersRemoved: removedTriggers,
            actionSetsRemoved: removedActionSets
        )
    }

    private func home(with identifier: String) -> HMHome? {
        homeManager.homes.first { $0.uniqueIdentifier.uuidString == identifier }
    }

    private func existingTrigger(with identifier: String, in home: HMHome) -> HMTrigger? {
        home.triggers.first { $0.uniqueIdentifier.uuidString == identifier }
    }

    private func writeActions(for requests: [HomeKitActionRequest], in home: HMHome) throws -> [HMAction] {
        let accessoriesByID = Dictionary(uniqueKeysWithValues: home.accessories.map { ($0.uniqueIdentifier.uuidString, $0) })
        var actions: [HMAction] = []

        for request in requests {
            guard let accessory = accessoriesByID[request.accessoryIdentifier] else {
                throw HomeKitControllerError.noWritableCharacteristics
            }

            // Scope writes to lightbulb services so a combo accessory (e.g. fan + light)
            // never has its non-light power state flipped by an alarm step.
            guard let characteristic = accessory.services
                .filter({ $0.serviceType == HMServiceTypeLightbulb })
                .flatMap(\.characteristics)
                .first(where: { $0.characteristicType == request.characteristicType }) else {
                throw HomeKitControllerError.noWritableCharacteristics
            }

            actions.append(
                HMCharacteristicWriteAction(
                    characteristic: characteristic,
                    targetValue: request.value.boxedValue
                )
            )
        }

        return actions
    }

    /// Builds an `HMEventTrigger` precondition requiring power-on for each listed accessory (AND). Returns `nil` when the list is empty.
    private func powerOnPredicate(home: HMHome, requiredOnAccessoryIdentifiers: [String]) throws -> NSPredicate? {
        let sortedIDs = Array(Set(requiredOnAccessoryIdentifiers)).sorted()
        guard !sortedIDs.isEmpty else {
            return nil
        }

        let accessoriesByID = Dictionary(uniqueKeysWithValues: home.accessories.map { ($0.uniqueIdentifier.uuidString, $0) })
        var subpredicates: [NSPredicate] = []

        for id in sortedIDs {
            guard let accessory = accessoriesByID[id] else {
                throw HomeKitControllerError.preconditionAccessoryUnavailable(id)
            }
            guard let powerCharacteristic = accessory.services
                .filter({ $0.serviceType == HMServiceTypeLightbulb })
                .flatMap(\.characteristics)
                .first(where: { $0.characteristicType == HMCharacteristicTypePowerState }) else {
                throw HomeKitControllerError.preconditionAccessoryUnavailable(id)
            }
            subpredicates.append(
                HMEventTrigger.predicateForEvaluatingTrigger(
                    powerCharacteristic,
                    relatedBy: .equalTo,
                    toValue: true
                )
            )
        }

        if subpredicates.count == 1 {
            return subpredicates[0]
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
    }

    private func event(for schedule: HomeKitTriggerSchedule) -> HMEvent {
        switch schedule {
        case .calendar(let fireDate, _):
            let normalizedFireDate = fireDate.roundedToMinute()
            return HMCalendarEvent(
                fire: calendarEventComponents(
                    for: normalizedFireDate,
                    isRepeating: isRepeating(schedule)
                )
            )
        case .significant(let reference, let offsetMinutes, _):
            return HMSignificantTimeEvent(
                significantEvent: significantEvent(for: reference),
                offset: significantOffset(minutes: offsetMinutes)
            )
        }
    }

    private func recurrences(for schedule: HomeKitTriggerSchedule) -> [DateComponents]? {
        schedule.recurrenceWeekdays.map { weekdays in
            weekdays.sorted().map { DateComponents(weekday: $0) }
        }
    }

    private func isRepeating(_ schedule: HomeKitTriggerSchedule) -> Bool {
        schedule.recurrenceWeekdays != nil
    }

    private func calendarEventComponents(
        for fireDate: Date,
        isRepeating: Bool,
        calendar: Calendar = .current
    ) -> DateComponents {
        if isRepeating {
            return calendar.dateComponents([.hour, .minute], from: fireDate)
        }

        return calendar.dateComponents([.month, .day, .hour, .minute], from: fireDate)
    }

    private func significantOffset(minutes: Int) -> DateComponents? {
        guard minutes != 0 else {
            return nil
        }
        return DateComponents(minute: minutes)
    }

    private func significantEvent(for reference: AlarmTimeReference) -> HMSignificantEvent {
        switch reference {
        case .clock:
            return .sunrise
        case .sunrise:
            return .sunrise
        case .sunset:
            return .sunset
        }
    }

    private func matchesEvent(_ events: [HMEvent], desired: HMEvent) -> Bool {
        guard events.count == 1 else {
            return false
        }
        switch (events.first, desired) {
        case (let existing as HMCalendarEvent, let desired as HMCalendarEvent):
            return normalizedCalendarEventComponents(existing.fireDateComponents) ==
                normalizedCalendarEventComponents(desired.fireDateComponents)
        case (let existing as HMSignificantTimeEvent, let desired as HMSignificantTimeEvent):
            return existing.significantEvent == desired.significantEvent &&
                existing.offset == desired.offset
        default:
            return false
        }
    }

    private func normalizedCalendarEventComponents(_ components: DateComponents) -> DateComponents {
        var normalized = DateComponents()
        normalized.month = components.month
        normalized.day = components.day
        normalized.hour = components.hour
        normalized.minute = components.minute
        return normalized
    }

    private func matchesRecurrences(_ lhs: [DateComponents]?, desired rhs: [DateComponents]?) -> Bool {
        let lhsWeekdays = Set(lhs?.compactMap(\.weekday) ?? [])
        let rhsWeekdays = Set(rhs?.compactMap(\.weekday) ?? [])
        return lhsWeekdays == rhsWeekdays
    }

    private func matchesPredicate(_ lhs: NSPredicate?, desired rhs: NSPredicate?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let lhs?, let rhs?):
            return lhs.predicateFormat == rhs.predicateFormat
        default:
            return false
        }
    }

    private func updatePredicate(for trigger: HMEventTrigger, desired predicate: NSPredicate?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            trigger.updatePredicate(predicate) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func finishLoading() {
        hasLoadedHomes = true
        let continuations = loadContinuations
        loadContinuations.removeAll()
        continuations.forEach { $0.resume() }
    }
}

extension HomeKitController: @preconcurrency HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in
            DawnLoopLogger.homeKit.debug("Home manager updated homes")
            finishLoading()
        }
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        Task { @MainActor in
            DawnLoopLogger.homeKit.debug("Home authorization updated: \(status.rawValue)")
            // The homes database only loads once authorized, so keep waiting for
            // homeManagerDidUpdateHomes when authorized. Unblocking here would let the
            // rest of the app read a transiently empty homes array and treat the user's
            // configured home and lights as gone. Denied and restricted states never
            // produce a homes callback, so unblock for those.
            if !status.contains(.authorized),
               status.contains(.determined) || status.contains(.restricted) {
                finishLoading()
            }
        }
    }
}

enum HomeKitControllerError: LocalizedError {
    case homeNotFound(String)
    case actionSetNotFound(String)
    case noWritableCharacteristics
    case preconditionAccessoryUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .homeNotFound(let identifier):
            return "The selected Apple Home (\(identifier)) is no longer available."
        case .actionSetNotFound(let identifier):
            return "The HomeKit action set (\(identifier)) could not be found."
        case .noWritableCharacteristics:
            return "The selected lights no longer expose writable characteristics for this alarm."
        case .preconditionAccessoryUnavailable(let accessoryId):
            return "Power state is required for trigger precondition, but accessory \(accessoryId) has no power characteristic in Home."
        }
    }
}

@MainActor
final class MockHomeKitController: HomeKitControllerProtocol {
    struct StoredActionSet: Equatable, Sendable {
        let identifier: String
        var name: String
        var requests: [HomeKitActionRequest]
    }

    struct StoredTrigger: Equatable, Sendable {
        let identifier: String
        var name: String
        var schedule: HomeKitTriggerSchedule
        var actionSetIdentifier: String
        var requiredOnAccessoryIdentifiers: [String]
        var executeOnce: Bool
        var isEnabled: Bool
    }

    private var status: HMHomeManagerAuthorizationStatus
    private var storedHomes: [HomeSnapshot]
    private var storedAccessories: [String: [AccessorySnapshot]]
    private var actionSets: [String: [String: StoredActionSet]]
    private var triggers: [String: [String: StoredTrigger]]
    private(set) var upsertActionSetCallCount = 0
    private(set) var upsertScheduledTriggerCallCount = 0

    init(
        status: HMHomeManagerAuthorizationStatus = [.determined, .authorized],
        homes: [HomeSnapshot] = [],
        accessories: [String: [AccessorySnapshot]] = [:]
    ) {
        self.status = status
        self.storedHomes = homes
        self.storedAccessories = accessories
        self.actionSets = [:]
        self.triggers = [:]
    }

    static func seededTestHome() -> MockHomeKitController {
        let homeID = "test-home-uuid-001"
        let home = HomeSnapshot(
            id: homeID,
            name: "Test Home",
            roomCount: 4,
            accessoryCount: 8,
            homeHubState: .connected
        )
        let accessories = [
            AccessorySnapshot(
                id: "test-accessory-living-room-001",
                homeIdentifier: homeID,
                name: "Living Room Light",
                roomName: "Living Room",
                capability: .fullColor,
                isReachable: true
            ),
            AccessorySnapshot(
                id: "test-accessory-bedroom-001",
                homeIdentifier: homeID,
                name: "Bedroom Light",
                roomName: "Bedroom",
                capability: .tunableWhite,
                isReachable: true
            ),
            AccessorySnapshot(
                id: "test-accessory-kitchen-001",
                homeIdentifier: homeID,
                name: "Kitchen Light",
                roomName: "Kitchen",
                capability: .brightnessOnly,
                isReachable: true
            ),
        ]

        return MockHomeKitController(
            homes: [home],
            accessories: [homeID: accessories]
        )
    }

    func setAuthorizationStatus(_ status: HMHomeManagerAuthorizationStatus) {
        self.status = status
    }

    func setHomes(_ homes: [HomeSnapshot]) {
        storedHomes = homes
    }

    func setAccessories(_ accessories: [AccessorySnapshot], for homeIdentifier: String) {
        storedAccessories[homeIdentifier] = accessories
    }

    func authorizationStatus() -> HMHomeManagerAuthorizationStatus {
        status
    }

    func ensureLoaded() async {}

    func homes() async -> [HomeSnapshot] {
        storedHomes
    }

    func accessories(in homeIdentifier: String) async -> [AccessorySnapshot] {
        storedAccessories[homeIdentifier] ?? []
    }

    func areSolarOneShotsDisabled(in homeIdentifier: String, triggerIDs: Set<String>) async -> Bool {
        guard status.contains(.authorized), storedHomes.contains(where: { $0.id == homeIdentifier }) else {
            return false
        }
        return !triggerIDs.isEmpty && triggerIDs.allSatisfy { id in
            guard let trigger = triggers[homeIdentifier]?[id], case .significant = trigger.schedule else {
                return false
            }
            return trigger.executeOnce && !trigger.isEnabled
        }
    }

    func matchesAutomation(
        in homeIdentifier: String, binding: AutomationBinding, expected: ExpectedAutomationBinding
    ) async -> Bool {
        guard let sceneID = binding.actionSetIdentifier, let triggerID = binding.triggerIdentifier,
              let scene = actionSets[homeIdentifier]?[sceneID],
              let trigger = triggers[homeIdentifier]?[triggerID],
              trigger.isEnabled, trigger.actionSetIdentifier == sceneID,
              trigger.requiredOnAccessoryIdentifiers.isEmpty,
              scene.requests.count == expected.actionRequests.count,
              expected.actionRequests.allSatisfy(scene.requests.contains)
        else {
            return false
        }
        if case .calendar(let actualDate, let days?) = trigger.schedule,
           case .calendar(let expectedDate, let expectedDays?) = expected.triggerSchedule {
            let calendar = Calendar.current
            return Set(days) == Set(expectedDays)
                && calendar.dateComponents([.hour, .minute], from: actualDate)
                    == calendar.dateComponents([.hour, .minute], from: expectedDate)
        }
        return trigger.schedule == expected.triggerSchedule
    }

    func upsertActionSet(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        requests: [HomeKitActionRequest]
    ) async throws -> HomeKitMutationResult {
        upsertActionSetCallCount += 1
        var homeActionSets = actionSets[homeIdentifier] ?? [:]
        let identifier = identifier ?? UUID().uuidString
        let created = homeActionSets[identifier] == nil
        homeActionSets[identifier] = StoredActionSet(
            identifier: identifier,
            name: name,
            requests: requests
        )
        actionSets[homeIdentifier] = homeActionSets
        return HomeKitMutationResult(identifier: identifier, created: created)
    }

    func upsertScheduledTrigger(
        homeIdentifier: String,
        identifier: String?,
        name: String,
        schedule: HomeKitTriggerSchedule,
        actionSetIdentifier: String,
        requiredOnAccessoryIdentifiers: [String],
        isEnabled: Bool
    ) async throws -> HomeKitMutationResult {
        upsertScheduledTriggerCallCount += 1
        var homeTriggers = triggers[homeIdentifier] ?? [:]
        let identifier = identifier ?? UUID().uuidString
        let created = homeTriggers[identifier] == nil
        homeTriggers[identifier] = StoredTrigger(
            identifier: identifier,
            name: name,
            schedule: schedule,
            actionSetIdentifier: actionSetIdentifier,
            requiredOnAccessoryIdentifiers: Array(Set(requiredOnAccessoryIdentifiers)).sorted(),
            executeOnce: schedule.recurrenceWeekdays == nil,
            isEnabled: isEnabled
        )
        triggers[homeIdentifier] = homeTriggers
        return HomeKitMutationResult(identifier: identifier, created: created)
    }

    func deleteActionSet(homeIdentifier: String, identifier: String) async throws {
        guard storedHomes.contains(where: { $0.id == homeIdentifier }) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }
        actionSets[homeIdentifier]?[identifier] = nil
    }

    func deleteTrigger(homeIdentifier: String, identifier: String) async throws {
        guard storedHomes.contains(where: { $0.id == homeIdentifier }) else {
            throw HomeKitControllerError.homeNotFound(homeIdentifier)
        }
        triggers[homeIdentifier]?[identifier] = nil
    }

    func removeObjects(prefixedBy prefix: String) async -> HomeKitNamespaceCleanupResult {
        var homesVisited = 0
        var removedTriggers = 0
        var removedActionSets = 0

        for home in storedHomes {
            homesVisited += 1

            let homeIdentifier = home.id
            let triggerMatches = storedTriggers(for: homeIdentifier).filter { $0.name.hasPrefix(prefix) }
            for trigger in triggerMatches {
                triggers[homeIdentifier]?[trigger.identifier] = nil
                removedTriggers += 1
            }

            let actionSetMatches = storedActionSets(for: homeIdentifier).filter { $0.name.hasPrefix(prefix) }
            for actionSet in actionSetMatches {
                actionSets[homeIdentifier]?[actionSet.identifier] = nil
                removedActionSets += 1
            }
        }

        return HomeKitNamespaceCleanupResult(
            homesVisited: homesVisited,
            triggersRemoved: removedTriggers,
            actionSetsRemoved: removedActionSets
        )
    }

    func storedActionSets(for homeIdentifier: String) -> [StoredActionSet] {
        Array(actionSets[homeIdentifier]?.values ?? Dictionary<String, StoredActionSet>().values)
    }

    func storedTriggers(for homeIdentifier: String) -> [StoredTrigger] {
        Array(triggers[homeIdentifier]?.values ?? Dictionary<String, StoredTrigger>().values)
    }
}

private extension Date {
    /// Rounds to the nearest whole minute so trigger times stay as close as possible
    /// to the canonical step plan instead of always firing early.
    func roundedToMinute(calendar: Calendar = .current) -> Date {
        let reference = addingTimeInterval(30)
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: reference)
        return calendar.date(from: components) ?? self
    }
}
