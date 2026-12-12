import Foundation
import SwiftData

@MainActor
final class AutomationRepairService {
    private let homeKitController: HomeKitControllerProtocol
    private let modelContainer: ModelContainer
    private let alarmRepository: WakeAlarmRepository
    private let generationService: AutomationGenerationService

    init(
        homeKitController: HomeKitControllerProtocol,
        modelContainer: ModelContainer,
        alarmRepository: WakeAlarmRepository,
        generationService: AutomationGenerationService
    ) {
        self.homeKitController = homeKitController
        self.modelContainer = modelContainer
        self.alarmRepository = alarmRepository
        self.generationService = generationService
    }

    func validateAlarm(_ alarm: WakeAlarm, schedule: WeekdaySchedule?) async -> ValidationStateSummary {
        if let completed = await completeFiredOneShotIfNeeded(alarm, schedule: schedule) {
            return completed
        }

        let summary = await validationSummary(for: alarm, schedule: schedule)
        guard !Task.isCancelled else { return summary }
        try? await alarmRepository.updateValidationState(
            for: alarm.id,
            state: summary.state,
            message: summary.message,
            requiresUserAction: summary.requiresUserAction
        )
        return summary
    }

    func repairAlarm(_ alarm: WakeAlarm, schedule: WeekdaySchedule?) async throws -> ValidationStateSummary {
        if let completed = await completeFiredOneShotIfNeeded(alarm, schedule: schedule) {
            return completed
        }

        let current = await validationSummary(for: alarm, schedule: schedule)
        if current.state == .valid || current.state == .invalidAccessories || current.state == .homeUnavailable || current.state == .permissionRevoked {
            try await alarmRepository.updateValidationState(
                for: alarm.id,
                state: current.state,
                message: current.message,
                requiresUserAction: current.requiresUserAction
            )
            return current
        }

        try await generationService.syncAlarm(alarm, schedule: schedule)
        return await validateAlarm(alarm, schedule: schedule)
    }

    /// A non-repeating alarm is done once its wake step has fired (the executeOnce
    /// HomeKit triggers disable themselves). Turn the alarm off like a regular clock
    /// alarm instead of leaving it claiming a next run forever.
    private func completeFiredOneShotIfNeeded(
        _ alarm: WakeAlarm,
        schedule: WeekdaySchedule?,
        now: Date = Date()
    ) async -> ValidationStateSummary? {
        guard alarm.isEnabled, !(schedule ?? .never).isRepeating else {
            return nil
        }

        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<AutomationBinding>()
        let alarmID = alarm.id
        descriptor.predicate = #Predicate { $0.alarmId == alarmID }
        let bindings = (try? context.fetch(descriptor)) ?? []

        if alarm.isSolarBased {
            // Solar triggers have no absolute fire date. Only retire a complete set
            // of disabled execute-once steps from the current alarm revision.
            let ids = Set(bindings.compactMap(\.triggerIdentifier))
            guard let homeID = alarm.homeIdentifier,
                  bindings.count == alarm.stepCount, ids.count == alarm.stepCount,
                  Set(bindings.map(\.stepNumber)) == Set(0..<alarm.stepCount),
                  bindings.allSatisfy({ ($0.lastVerifiedAt ?? $0.createdAt) >= alarm.updatedAt }),
                  await homeKitController.areSolarOneShotsDisabled(in: homeID, triggerIDs: ids)
            else { return nil }
        } else {
            // An edit after the last fire means stale bindings from a previous run.
            guard let lastFire = bindings.compactMap(\.scheduledTime).max(),
                  lastFire < now, alarm.updatedAt <= lastFire else { return nil }
        }

        guard !Task.isCancelled else { return nil }
        do {
            try await alarmRepository.setAlarmEnabled(alarm, enabled: false)
            try await generationService.removeAutomations(for: alarm)
        } catch {
            return cleanupNeeded
        }
        let summary = ValidationStateSummary(
            state: .valid,
            message: "One-time alarm finished. Turn it on again to reschedule it.",
            requiresUserAction: false,
            lastUpdated: now
        )
        try? await alarmRepository.updateValidationState(
            for: alarm.id,
            state: summary.state,
            message: summary.message,
            requiresUserAction: summary.requiresUserAction
        )
        return summary
    }

    private var cleanupNeeded: ValidationStateSummary {
        ValidationStateSummary(
            state: .outOfSync,
            message: "Apple Home still has steps for this alarm. Retry cleanup to remove them.",
            requiresUserAction: true,
            lastUpdated: Date()
        )
    }

    private func validationSummary(for alarm: WakeAlarm, schedule: WeekdaySchedule?) async -> ValidationStateSummary {
        guard alarm.isEnabled else {
            let alarmID = alarm.id
            let query = FetchDescriptor<AutomationBinding>(predicate: #Predicate { $0.alarmId == alarmID })
            guard (try? ModelContext(modelContainer).fetchCount(query)) == 0 else {
                return cleanupNeeded
            }
            return ValidationStateSummary(
                state: .valid,
                message: "Alarm is disabled.",
                requiresUserAction: false,
                lastUpdated: Date()
            )
        }

        await homeKitController.ensureLoaded()
        guard homeKitController.authorizationStatus().contains(.authorized) else {
            return ValidationStateSummary(
                state: .permissionRevoked,
                message: "Home access is no longer authorized.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        guard let homeIdentifier = alarm.homeIdentifier else {
            return ValidationStateSummary(
                state: .homeUnavailable,
                message: "Choose an Apple Home for this alarm.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        let homes = await homeKitController.homes()
        guard let home = homes.first(where: { $0.id == homeIdentifier }) else {
            return ValidationStateSummary(
                state: .homeUnavailable,
                message: "The selected Apple Home is no longer available.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        guard home.homeHubState == .connected else {
            return ValidationStateSummary(
                state: .homeUnavailable,
                message: "Check the home hub in \(home.name), then try again.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        let accessories = await homeKitController.accessories(in: homeIdentifier)
            .filter { $0.capability.supportsBrightness }
        let availableAccessoryIDs = Set(accessories.map(\.id))
        let selectedAccessoryIDs = Set(alarm.selectedAccessoryIdentifiers)

        guard !selectedAccessoryIDs.isEmpty else {
            return ValidationStateSummary(
                state: .invalidAccessories,
                message: "Select at least one light for this alarm.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        let missingAccessories = selectedAccessoryIDs.subtracting(availableAccessoryIDs)
        guard missingAccessories.isEmpty else {
            return ValidationStateSummary(
                state: .invalidAccessories,
                message: "One or more selected lights are no longer available.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        // Mirror syncAlarm's accessory filter exactly - including unsupported
        // accessories here would degrade the plan differently than generation did
        // and flag healthy alarms with a value drift that repair can never fix.
        let expectedBindings = generationService.expectedBindings(
            for: alarm,
            schedule: schedule,
            accessories: accessories.filter {
                selectedAccessoryIDs.contains($0.id) && $0.capability.supportsBrightness
            }
        )

        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<AutomationBinding>()
        let alarmID = alarm.id
        descriptor.predicate = #Predicate { $0.alarmId == alarmID }

        let allBindings = (try? context.fetch(descriptor)) ?? []
        if allBindings.isEmpty {
            return ValidationStateSummary(
                state: .outOfSync,
                message: "Home automation has not been created yet.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        // For a one-shot alarm mid-ramp, steps that already fired are intentionally
        // absent from the expected set; ignore their bindings instead of flagging drift.
        let isRepeating = (schedule ?? .never).isRepeating
        let now = Date()
        let bindings: [AutomationBinding]
        if !isRepeating, alarm.timeReference == .clock {
            bindings = allBindings.filter { ($0.scheduledTime ?? .distantFuture) > now }
        } else {
            bindings = allBindings
        }

        let expectedKeys = Set(expectedBindings.map(\.bindingKey))
        let actualKeys = Set(bindings.map(BindingKey.init(binding:)))
        if expectedKeys != actualKeys || bindings.count != expectedBindings.count {
            return ValidationStateSummary(
                state: .outOfSync,
                message: "Home automation bindings are missing or outdated.",
                requiresUserAction: true,
                lastUpdated: Date()
            )
        }

        let calendar = Calendar.current
        for expected in expectedBindings {
            guard let binding = bindings.first(where: {
                $0.stepNumber == expected.stepNumber && $0.weekday == expected.weekday
            }) else {
                return ValidationStateSummary(
                    state: .outOfSync,
                    message: "Home automation bindings are incomplete.",
                    requiresUserAction: true,
                    lastUpdated: Date()
                )
            }

            guard await homeKitController.matchesAutomation(
                in: homeIdentifier, binding: binding, expected: expected
            ) else {
                binding.markInvalid(reason: "HomeKit scene or schedule mismatch")
                try? context.save()
                return ValidationStateSummary(
                    state: .outOfSync,
                    message: "A scene or schedule changed in Apple Home.",
                    requiresUserAction: true,
                    lastUpdated: Date()
                )
            }

            if let expectedScheduledTime = expected.scheduledTime {
                guard let scheduledTime = binding.scheduledTime else {
                    binding.markInvalid(reason: "Scheduled time missing from binding")
                    try? context.save()
                    return ValidationStateSummary(
                        state: .outOfSync,
                        message: "The next HomeKit run time drifted and needs repair.",
                        requiresUserAction: true,
                        lastUpdated: Date()
                    )
                }

                // Repeating triggers fire at a time of day on recurrence weekdays, so the
                // absolute occurrence advancing past each firing is normal, not drift.
                // Comparing absolute dates here is what used to flag every healthy
                // repeating alarm as "Needs Repair" the morning after it ran.
                let drifted: Bool
                if isRepeating {
                    let expectedTime = calendar.dateComponents([.hour, .minute], from: expectedScheduledTime)
                    let actualTime = calendar.dateComponents([.hour, .minute], from: scheduledTime)
                    drifted = expectedTime != actualTime
                } else {
                    drifted = abs(scheduledTime.timeIntervalSince(expectedScheduledTime)) > 61
                }

                if drifted {
                    binding.markInvalid(reason: "Scheduled time drifted from expected plan")
                    try? context.save()
                    return ValidationStateSummary(
                        state: .outOfSync,
                        message: "The next HomeKit run time drifted and needs repair.",
                        requiresUserAction: true,
                        lastUpdated: Date()
                    )
                }
            }

            // Catch value drift (edits that never reached HomeKit, partial syncs).
            let valuesMatch = binding.brightness == expected.step.brightness
                && binding.colorTemperature == expected.step.colorTemperature
                && binding.hue == expected.step.hue
                && binding.saturation == expected.step.saturation
            guard valuesMatch else {
                binding.markInvalid(reason: "Light settings drifted from the alarm plan")
                try? context.save()
                return ValidationStateSummary(
                    state: .outOfSync,
                    message: "Light settings drifted from this alarm and need repair.",
                    requiresUserAction: true,
                    lastUpdated: Date()
                )
            }

            binding.markVerified()
        }

        try? context.save()
        return ValidationStateSummary(
            state: .valid,
            message: "Home automation is healthy.",
            requiresUserAction: false,
            lastUpdated: Date()
        )
    }
}
