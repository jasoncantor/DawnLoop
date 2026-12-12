import XCTest
import HomeKit
import SwiftData
@testable import DawnLoop

@MainActor
final class AutomationServicesTests: XCTestCase {
    var modelContainer: ModelContainer!
    var repository: WakeAlarmRepository!
    var controller: MockHomeKitController!
    var generationService: AutomationGenerationService!
    var repairService: AutomationRepairService!

    override func setUp() async throws {
        let schema = Schema([
            WakeAlarm.self,
            WakeAlarmSchedule.self,
            ValidationStateRecord.self,
            AutomationBinding.self,
            HomeReference.self,
            AccessoryReference.self,
            OnboardingCompletion.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        modelContainer = try? ModelContainer(for: schema, configurations: [configuration])
        repository = WakeAlarmRepository(modelContainer: modelContainer)
        controller = MockHomeKitController.seededTestHome()
        generationService = AutomationGenerationService(
            homeKitController: controller,
            modelContainer: modelContainer,
            alarmRepository: repository
        )
        repairService = AutomationRepairService(
            homeKitController: controller,
            modelContainer: modelContainer,
            alarmRepository: repository,
            generationService: generationService
        )
    }

    override func tearDown() async throws {
        modelContainer = nil
        repository = nil
        controller = nil
        generationService = nil
        repairService = nil
    }

    func testSyncAlarm_CreatesBindingsAndHomeKitObjects() async throws {
        let alarm = WakeAlarm(
            name: "Wake Up",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        XCTAssertFalse(bindings.isEmpty)
        XCTAssertFalse(controller.storedActionSets(for: "test-home-uuid-001").isEmpty)
        XCTAssertFalse(controller.storedTriggers(for: "test-home-uuid-001").isEmpty)
    }

    func testOneShotChartUsesOnlyStepsScheduledAfterSavingMidRamp() async throws {
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 2, day: 10, hour: 6, minute: 45
        )))
        let alarm = WakeAlarm(name: "Late start", wakeTimeSeconds: 7 * 3600, durationMinutes: 30, stepCount: 4)
        let planned = generationService.expectedBindings(
            for: alarm, schedule: .never, accessories: [], now: now
        )
        XCTAssertEqual(planned.map(\.stepNumber), [2, 3])
        let editor = AlarmEditorState()
        alarm.selectedAccessoryIdentifiers = ["light"]
        editor.load(alarm: alarm, availableAccessories: [
            AccessoryViewModel(from: AccessoryReference(
                homeKitIdentifier: "light", name: "Lamp", homeIdentifier: "home",
                roomName: "Bedroom", capability: .brightnessOnly
            ))
        ])
        editor.regeneratePreview(now: now)
        XCTAssertEqual(editor.previewSteps.map(\.brightness), planned.map(\.step.brightness))
        XCTAssertEqual(editor.previewSteps.map(\.timestamp), planned.compactMap(\.scheduledTime))
        editor.regeneratePreview(now: now.addingTimeInterval(5 * 60))
        XCTAssertEqual(editor.previewSteps.map(\.brightness), [alarm.targetBrightness])
        editor.setRepeatPreset(.everyDay)
        editor.regeneratePreview(now: now)
        XCTAssertEqual(editor.previewSteps.count, 4)
        let context = ModelContext(modelContainer)
        for binding in planned {
            context.insert(AutomationBinding(
                alarmId: alarm.id, stepNumber: binding.stepNumber,
                scheduledTime: binding.scheduledTime, brightness: binding.step.brightness
            ))
        }
        try context.save()

        let service = AutomationBindingService(modelContainer: modelContainer)
        let steps = await service.scheduledClockSteps(for: alarm.id)
        XCTAssertEqual(steps.map(\.brightness), planned.map(\.step.brightness))
        XCTAssertEqual(steps.first?.timestamp, now.addingTimeInterval(5 * 60))
        let item = AlarmListItem(
            alarm: alarm, schedule: .never,
            validation: ValidationStateSummary(state: .valid, message: nil, requiresUserAction: false, lastUpdated: now),
            nextRunDate: steps.last?.timestamp, steps: steps
        )
        XCTAssertEqual(item.rampMinutes, 10)
    }

    func testSwitchingToAdaptiveLightingReplacesManualColorInEveryScene() async throws {
        let homeID = "test-home-uuid-001"
        let lights = await controller.accessories(in: homeID)
        let alarm = WakeAlarm(
            name: "Sunrise", wakeTimeSeconds: 7 * 3600, durationMinutes: 30,
            stepCount: 3, gradientCurve: .linear, colorMode: .fullColor,
            startBrightness: 10, targetBrightness: 90, targetHue: 40, targetSaturation: 80,
            selectedAccessoryIdentifiers: lights.map(\.id), homeIdentifier: homeID
        )
        try await repository.saveAlarm(alarm, schedule: .everyDay)
        try await generationService.syncAlarm(alarm, schedule: .everyDay)
        let manual = controller.storedActionSets(for: homeID).flatMap(\.requests)
        XCTAssertTrue(manual.contains { $0.characteristicType == HMCharacteristicTypeHue })
        XCTAssertTrue(manual.contains { $0.characteristicType == HMCharacteristicTypeColorTemperature })

        let editor = AlarmEditorState()
        let accessories = lights.map { light in
            AccessoryViewModel(
                id: light.id, homeKitIdentifier: light.id, name: light.name,
                roomName: light.roomName, capability: light.capability,
                isSelected: true, isReachable: true
            )
        }
        editor.load(alarm: alarm, availableAccessories: accessories, schedule: .everyDay)
        editor.colorMode = .colorTemperature
        editor.colorMode = .adaptiveLighting
        editor.regeneratePreview()
        XCTAssertEqual(editor.previewSteps.map(\.brightness), [10, 50, 90])
        XCTAssertTrue(editor.previewSteps.allSatisfy {
            $0.colorTemperature == nil && $0.hue == nil && $0.saturation == nil
        })
        let edited = try XCTUnwrap(editor.createAlarm())
        edited.homeIdentifier = homeID
        try await repository.saveAlarm(edited, schedule: .everyDay)
        let saved = await repository.fetchAlarm(byId: alarm.id)
        let adaptive = try XCTUnwrap(saved)
        XCTAssertEqual(adaptive.colorMode, .adaptiveLighting)
        XCTAssertNil(adaptive.targetColorTemperature)
        XCTAssertNil(adaptive.targetHue)
        XCTAssertNil(adaptive.targetSaturation)

        try await generationService.syncAlarm(adaptive, schedule: .everyDay)
        let scenes = controller.storedActionSets(for: homeID)
        XCTAssertEqual(scenes.count, 3)
        for scene in scenes {
            for light in lights {
                let requests = scene.requests.filter { $0.accessoryIdentifier == light.id }
                XCTAssertEqual(requests.map(\.characteristicType).sorted(),
                               [HMCharacteristicTypePowerState, HMCharacteristicTypeBrightness].sorted())
            }
        }
        let validation = await repairService.validateAlarm(adaptive, schedule: .everyDay)
        XCTAssertEqual(validation.state, .valid)
    }

    func testWarmLightSkipsOnlyTemperatureOnRGBLights() async throws {
        let homeID = "test-home-uuid-001"
        let rgb = AccessorySnapshot(
            id: "rgb", homeIdentifier: homeID, name: "RGB", roomName: "Bedroom",
            capability: .rgbOnly, isReachable: true
        )
        let lights = await controller.accessories(in: homeID)
        let white = try XCTUnwrap(lights.first { $0.capability == .tunableWhite })
        controller.setAccessories([rgb, white], for: homeID)
        let alarm = WakeAlarm(
            name: "Warm", wakeTimeSeconds: 7 * 3600, colorMode: .colorTemperature,
            selectedAccessoryIdentifiers: [rgb.id, white.id], homeIdentifier: homeID
        )
        try await repository.saveAlarm(alarm, schedule: .everyDay)
        try await generationService.syncAlarm(alarm, schedule: .everyDay)
        let scenes = controller.storedActionSets(for: homeID)
        XCTAssertEqual(scenes.count, alarm.stepCount)
        for scene in scenes {
            let rgbTypes = scene.requests.filter { $0.accessoryIdentifier == rgb.id }.map(\.characteristicType)
            XCTAssertTrue(rgbTypes.contains(HMCharacteristicTypeBrightness))
            XCTAssertFalse(rgbTypes.contains(HMCharacteristicTypeColorTemperature))
            XCTAssertTrue(scene.requests.contains {
                $0.accessoryIdentifier == white.id && $0.characteristicType == HMCharacteristicTypeColorTemperature
            })
        }
        let validation = await repairService.validateAlarm(alarm, schedule: .everyDay)
        XCTAssertEqual(validation.state, .valid)
    }

    func testRepairDetectsChangesInsideExistingHomeKitObjects() async throws {
        let homeID = "test-home-uuid-001"
        let alarm = WakeAlarm(
            name: "School", wakeTimeSeconds: 7 * 3600,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"], homeIdentifier: homeID
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays)
        try await generationService.syncAlarm(alarm, schedule: .weekdays)
        let trigger = try XCTUnwrap(controller.storedTriggers(for: homeID).first)
        _ = try await controller.upsertScheduledTrigger(
            homeIdentifier: homeID, identifier: trigger.identifier, name: trigger.name,
            schedule: trigger.schedule, actionSetIdentifier: trigger.actionSetIdentifier,
            requiredOnAccessoryIdentifiers: [], isEnabled: false
        )
        let disabled = await repairService.validateAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(disabled.state, .outOfSync)
        let repaired = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(repaired.state, .valid)

        let scene = try XCTUnwrap(controller.storedActionSets(for: homeID).first)
        _ = try await controller.upsertActionSet(
            homeIdentifier: homeID, identifier: scene.identifier, name: scene.name,
            requests: Array(scene.requests.dropLast())
        )
        let changed = await repairService.validateAlarm(alarm, schedule: .weekdays)
        XCTAssertTrue(changed.isActionable)
        let restored = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(restored.state, .valid)
        let writes = controller.upsertActionSetCallCount
        _ = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(controller.upsertActionSetCallCount, writes)
    }

    func testRepairRemovesDuplicateBindingWithoutDeletingSharedSceneOrTrigger() async throws {
        let homeID = "test-home-uuid-001"
        let alarm = WakeAlarm(
            name: "Morning", wakeTimeSeconds: 7 * 3600,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"], homeIdentifier: homeID
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays)
        try await generationService.syncAlarm(alarm, schedule: .weekdays)
        let context = ModelContext(modelContainer)
        let binding = try XCTUnwrap(context.fetch(FetchDescriptor<AutomationBinding>()).first)
        context.insert(AutomationBinding(
            alarmId: alarm.id, stepNumber: binding.stepNumber,
            actionSetIdentifier: binding.actionSetIdentifier, triggerIdentifier: binding.triggerIdentifier
        ))
        try context.save()

        let drift = await repairService.validateAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(drift.state, .outOfSync)
        let repaired = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(repaired.state, .valid)
        XCTAssertEqual(controller.storedTriggers(for: homeID).count, alarm.stepCount)
        XCTAssertEqual(controller.storedActionSets(for: homeID).count, alarm.stepCount)
    }

    func testSolarPreviewsUseRequestedLocalDayAcrossUTCMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 21)))
        let sunset = try XCTUnwrap(SolarEventCalculator.sunset(
            on: day, coordinate: SolarCoordinate(latitude: 34, longitude: -118), calendar: calendar
        ))
        XCTAssertTrue(calendar.isDate(sunset, inSameDayAs: day))
        XCTAssertEqual(calendar.component(.hour, from: sunset), 20)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let sunrise = try XCTUnwrap(SolarEventCalculator.sunrise(
            on: day, coordinate: SolarCoordinate(latitude: 35, longitude: 139), calendar: calendar
        ))
        XCTAssertTrue(calendar.isDate(sunrise, inSameDayAs: day))
        XCTAssertEqual(calendar.component(.hour, from: sunrise), 4)
    }

    func testResetCleansReachableHomeAndKeepsMissingHomeForRetry() async throws {
        let homeID = "test-home-uuid-001"
        let homes = await controller.homes()
        let other = HomeSnapshot(
            id: "other-home", name: "Other", roomCount: 1, accessoryCount: 1, homeHubState: .connected
        )
        controller.setHomes(homes + [other])
        controller.setAccessories([
            AccessorySnapshot(
                id: "lamp", homeIdentifier: other.id, name: "Lamp", roomName: "Bedroom",
                capability: .brightnessOnly, isReachable: true
            )
        ], for: other.id)
        let reachable = WakeAlarm(
            name: "Home", wakeTimeSeconds: 7 * 3600,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"], homeIdentifier: homeID
        )
        let missing = WakeAlarm(
            name: "Away", wakeTimeSeconds: 8 * 3600,
            selectedAccessoryIdentifiers: ["lamp"], homeIdentifier: other.id
        )
        for alarm in [reachable, missing] {
            try await repository.saveAlarm(alarm, schedule: .everyDay)
            try await generationService.syncAlarm(alarm, schedule: .everyDay)
        }
        controller.setHomes(homes)
        let reset = try await generationService.resetDawnLoopArtifacts()
        XCTAssertEqual(reset.bindingsCleared, reachable.stepCount)
        XCTAssertEqual(reset.bindingsRetained, missing.stepCount)
        XCTAssertTrue(controller.storedTriggers(for: homeID).isEmpty)
        XCTAssertTrue(controller.storedActionSets(for: homeID).isEmpty)
        XCTAssertEqual(controller.storedTriggers(for: other.id).count, missing.stepCount)
        let remaining = try ModelContext(modelContainer).fetch(FetchDescriptor<AutomationBinding>())
        XCTAssertEqual(remaining.count, missing.stepCount)
        XCTAssertTrue(remaining.allSatisfy { $0.alarmId == missing.id })

        controller.setHomes(homes + [other])
        let retried = try await generationService.resetDawnLoopArtifacts()
        XCTAssertEqual(retried.bindingsRetained, 0)
        XCTAssertEqual(retried.bindingsCleared, missing.stepCount)
        XCTAssertTrue(controller.storedTriggers(for: other.id).isEmpty)
    }

    func testDisabledAlarmRetainsCleanupAfterHomeDisappears() async throws {
        let homes = await controller.homes()
        let alarm = WakeAlarm(
            name: "Weekend", wakeTimeSeconds: 8 * 3600,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"], homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays)
        try await generationService.syncAlarm(alarm, schedule: .weekdays)
        alarm.isEnabled = false
        try await repository.saveAlarm(alarm)
        controller.setHomes([])
        do {
            try await generationService.removeAutomations(for: alarm, markDisabled: true)
            XCTFail("An unavailable home must leave its bindings for retry")
        } catch AutomationGenerationError.cleanupIncomplete {}
        let failed = await repairService.validateAlarm(alarm, schedule: .weekdays)
        XCTAssertTrue(failed.isActionable)
        controller.setHomes(homes)
        let result = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(result.state, .valid)
        XCTAssertTrue(controller.storedTriggers(for: "test-home-uuid-001").isEmpty)
        XCTAssertTrue(controller.storedActionSets(for: "test-home-uuid-001").isEmpty)
    }

    func testRemoveAutomations_CleansBindings() async throws {
        let alarm = WakeAlarm(
            name: "Disable Me",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)
        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        try await generationService.removeAutomations(for: alarm, markDisabled: true)

        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        XCTAssertTrue(bindings.isEmpty)
    }

    func testRepairAlarm_FixesMissingTrigger() async throws {
        let alarm = WakeAlarm(
            name: "Repair Me",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)
        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        let homeID = "test-home-uuid-001"
        let triggerID = try XCTUnwrap(controller.storedTriggers(for: homeID).first?.identifier)
        try await controller.deleteTrigger(homeIdentifier: homeID, identifier: triggerID)

        let preRepair = await repairService.validateAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(preRepair.state, .outOfSync)

        let repaired = try await repairService.repairAlarm(alarm, schedule: .weekdays)
        XCTAssertEqual(repaired.state, .valid)
    }

    func testValidateAlarm_MissingScheduledTimeCountsAsDrift() async throws {
        let alarm = WakeAlarm(
            name: "Missing Scheduled Time",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)
        try await generationService.syncAlarm(alarm, schedule: .never)

        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<AutomationBinding>()
        let alarmID = alarm.id
        descriptor.predicate = #Predicate { $0.alarmId == alarmID }
        let bindings = try context.fetch(descriptor)
        let binding = try XCTUnwrap(bindings.first)
        binding.scheduledTime = nil
        try context.save()

        let summary = await repairService.validateAlarm(alarm, schedule: .never)

        XCTAssertEqual(summary.state, .outOfSync)
        XCTAssertEqual(summary.message, "The next HomeKit run time drifted and needs repair.")
        XCTAssertTrue(summary.requiresUserAction)
    }

    func testSyncAlarm_ReusesScenesAcrossRepeatingDays() async throws {
        let alarm = WakeAlarm(
            name: "Weekday Light Alarm",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        XCTAssertEqual(controller.upsertActionSetCallCount, WakeAlarmStepPlanner.defaultStepCount)
        // One trigger per step; the repeat days ride on each trigger's recurrence set.
        XCTAssertEqual(controller.upsertScheduledTriggerCallCount, WakeAlarmStepPlanner.defaultStepCount)

        let triggers = controller.storedTriggers(for: "test-home-uuid-001")
        XCTAssertEqual(triggers.count, WakeAlarmStepPlanner.defaultStepCount)
        XCTAssertTrue(
            triggers.allSatisfy {
                Set($0.schedule.recurrenceWeekdays ?? []) == Set(WeekdaySchedule.weekdays.weekdayNumbers)
            }
        )
    }

    func testSyncAlarm_RampCrossingMidnight_ShiftsRecurrenceWeekdaysBack() async throws {
        // Wake at 00:05 on weekdays with a 30-minute ramp: most steps fire the
        // evening before, so their recurrences must run on the previous weekdays.
        let alarm = WakeAlarm(
            name: "Just After Midnight",
            wakeTimeSeconds: 5 * 60,
            durationMinutes: 30,
            gradientCurve: .linear,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        let accessories = await controller.accessories(in: "test-home-uuid-001")
            .filter { $0.id == "test-accessory-living-room-001" }

        let bindings = generationService.expectedBindings(
            for: alarm,
            schedule: .weekdays,
            accessories: accessories
        )
        XCTAssertEqual(bindings.count, WakeAlarmStepPlanner.defaultStepCount)

        let configuredWeekdays = Set(WeekdaySchedule.weekdays.weekdayNumbers) // Mon-Fri
        let shiftedWeekdays = Set([1, 2, 3, 4, 5]) // Sun-Thu

        let firstStep = try XCTUnwrap(bindings.first(where: { $0.stepNumber == 0 }))
        XCTAssertEqual(
            Set(firstStep.triggerSchedule.recurrenceWeekdays ?? []),
            shiftedWeekdays,
            "Steps firing before midnight must recur on the previous weekday"
        )

        let wakeStep = try XCTUnwrap(bindings.max(by: { $0.stepNumber < $1.stepNumber }))
        XCTAssertEqual(
            Set(wakeStep.triggerSchedule.recurrenceWeekdays ?? []),
            configuredWeekdays,
            "The wake step itself fires on the configured weekdays"
        )
    }

    func testValidateAlarm_RepeatingAlarm_StaysValidAfterOccurrencePasses() async throws {
        let alarm = WakeAlarm(
            name: "Every Morning",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .everyDay, validationState: .needsSync)
        try await generationService.syncAlarm(alarm, schedule: .everyDay)

        // Simulate the alarm having fired: the stored next-occurrence dates are now in
        // the past, but the HomeKit triggers (time-of-day + weekday recurrence) are
        // unchanged and perfectly healthy.
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<AutomationBinding>()
        let alarmID = alarm.id
        descriptor.predicate = #Predicate { $0.alarmId == alarmID }
        for binding in try context.fetch(descriptor) {
            if let scheduledTime = binding.scheduledTime {
                binding.scheduledTime = Calendar.current.date(byAdding: .day, value: -7, to: scheduledTime)
            }
        }
        try context.save()

        let summary = await repairService.validateAlarm(alarm, schedule: .everyDay)

        XCTAssertEqual(
            summary.state, .valid,
            "A healthy repeating alarm must not be flagged for repair just because its last occurrence passed"
        )
    }

    func testRepairDoesNotRearmCompletedSolarOneShot() async throws {
        let homeID = "test-home-uuid-001"
        let alarm = WakeAlarm(
            name: "Dawn", wakeTimeSeconds: 7 * 3600, timeReference: .sunrise,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"], homeIdentifier: homeID
        )
        try await repository.saveAlarm(alarm, schedule: .never)
        try await generationService.syncAlarm(alarm, schedule: .never)
        let triggers = controller.storedTriggers(for: homeID)
        XCTAssertEqual(triggers.count, alarm.stepCount)
        for trigger in triggers {
            _ = try await controller.upsertScheduledTrigger(
                homeIdentifier: homeID, identifier: trigger.identifier, name: trigger.name,
                schedule: trigger.schedule, actionSetIdentifier: trigger.actionSetIdentifier,
                requiredOnAccessoryIdentifiers: [], isEnabled: false
            )
        }
        let writes = controller.upsertScheduledTriggerCallCount
        let stored = await repository.fetchAlarm(byId: alarm.id)
        let result = try await repairService.repairAlarm(XCTUnwrap(stored), schedule: .never)
        let finished = await repository.fetchAlarm(byId: alarm.id)
        XCTAssertEqual(result.state, .valid)
        XCTAssertEqual(finished?.isEnabled, false)
        XCTAssertEqual(controller.upsertScheduledTriggerCallCount, writes)
        XCTAssertTrue(controller.storedTriggers(for: homeID).isEmpty)
    }

    func testValidateAlarm_FiredOneShot_DisablesItself() async throws {
        let alarm = WakeAlarm(
            name: "One Time Alarm",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)
        try await generationService.syncAlarm(alarm, schedule: .never)

        // Backdate every step: the executeOnce triggers have all fired. The alarm
        // itself was last edited before the fire (the normal create-then-fire timeline).
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<AutomationBinding>()
        let alarmID = alarm.id
        descriptor.predicate = #Predicate { $0.alarmId == alarmID }
        for binding in try context.fetch(descriptor) {
            if let scheduledTime = binding.scheduledTime {
                binding.scheduledTime = Calendar.current.date(byAdding: .day, value: -2, to: scheduledTime)
            }
        }
        var alarmDescriptor = FetchDescriptor<WakeAlarm>()
        alarmDescriptor.predicate = #Predicate { $0.id == alarmID }
        let storedAlarm = try XCTUnwrap(try context.fetch(alarmDescriptor).first)
        storedAlarm.updatedAt = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -3, to: Date()))
        try context.save()

        let maybeRefetched = await repository.fetchAlarm(byId: alarm.id)
        let refetchedForValidation = try XCTUnwrap(maybeRefetched)
        let summary = await repairService.validateAlarm(refetchedForValidation, schedule: .never)

        XCTAssertEqual(summary.state, .valid)
        let refetched = await repository.fetchAlarm(byId: alarm.id)
        XCTAssertEqual(refetched?.isEnabled, false, "A fired one-time alarm should turn itself off")
    }

    func testSyncAlarm_DoesNotGateTriggersOnCurrentLightPowerState() async throws {
        let alarm = WakeAlarm(
            name: "Bedroom Light Alarm",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: [
                "test-accessory-living-room-001",
                "test-accessory-bedroom-001",
            ],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        let triggers = controller.storedTriggers(for: "test-home-uuid-001")
        XCTAssertFalse(triggers.isEmpty)
        XCTAssertTrue(
            triggers.allSatisfy {
                $0.requiredOnAccessoryIdentifiers.isEmpty
            }
        )
    }

    func testMockUpsertScheduledTrigger_SortsRequiredOnAccessoryIdentifiers() async throws {
        let homeID = "test-home-uuid-001"
        let actionSet = try await controller.upsertActionSet(
            homeIdentifier: homeID,
            identifier: nil,
            name: "precondition.test.scene",
            requests: []
        )
        _ = try await controller.upsertScheduledTrigger(
            homeIdentifier: homeID,
            identifier: nil,
            name: "precondition.test.trigger",
            schedule: .calendar(fireDate: Date(), weekdays: nil),
            actionSetIdentifier: actionSet.identifier,
            requiredOnAccessoryIdentifiers: ["zebra-id", "alpha-id", "alpha-id"],
            isEnabled: true
        )
        let trigger = try XCTUnwrap(controller.storedTriggers(for: homeID).first)
        XCTAssertEqual(trigger.requiredOnAccessoryIdentifiers, ["alpha-id", "zebra-id"])
    }

    // One-shot ramps omit elapsed steps, so full-ramp tests need a future start.
    private var futureWakeTime: Int {
        ((Calendar.current.component(.hour, from: Date()) + 3) % 24) * 3600
    }

    func testSyncAlarm_FirstStepSceneAlwaysTurnsLightOnAndAppliesStepZeroBrightness() async throws {
        let alarm = WakeAlarm(
            name: "Low Start Brightness Alarm",
            wakeTimeSeconds: futureWakeTime,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 60,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

        let plannedStepZero = try XCTUnwrap(WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount).first)
        try await generationService.syncAlarm(alarm, schedule: .never)

        let stepZeroScene = try XCTUnwrap(
            controller
                .storedActionSets(for: "test-home-uuid-001")
                .first(where: { $0.name.contains(".step.0.scene") })
        )

        XCTAssertTrue(
            stepZeroScene.requests.contains(
                HomeKitActionRequest(
                    accessoryIdentifier: "test-accessory-living-room-001",
                    characteristicType: HMCharacteristicTypePowerState,
                    value: .bool(true)
                )
            )
        )
        XCTAssertTrue(
            stepZeroScene.requests.contains(
                HomeKitActionRequest(
                    accessoryIdentifier: "test-accessory-living-room-001",
                    characteristicType: HMCharacteristicTypeBrightness,
                    value: .int(plannedStepZero.brightness)
                )
            )
        )
    }

    func testSyncAlarm_PreflightDisagreementCannotAbortStepZeroSchedule() async throws {
        let alarm = WakeAlarm(
            name: "No Preflight Gating Alarm",
            wakeTimeSeconds: futureWakeTime,
            durationMinutes: 15,
            gradientCurve: .linear,
            colorMode: .brightnessOnly,
            startBrightness: 1,
            targetBrightness: 80,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-bedroom-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .never)

        let firstStepTrigger = try XCTUnwrap(
            controller
                .storedTriggers(for: "test-home-uuid-001")
                .first(where: { $0.name.contains(".step.0.trigger") })
        )
        XCTAssertTrue(firstStepTrigger.requiredOnAccessoryIdentifiers.isEmpty)
        XCTAssertEqual(firstStepTrigger.isEnabled, true)
    }

    func testSyncAlarm_SunriseAlarm_UsesSignificantTimeTriggersWithOffsets() async throws {
        let alarm = WakeAlarm(
            name: "Sunrise Light Alarm",
            wakeTimeSeconds: 7 * 3600,
            timeReference: .sunrise,
            timeOffsetMinutes: -15,
            durationMinutes: 30,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        let triggers = controller.storedTriggers(for: "test-home-uuid-001")
        XCTAssertEqual(triggers.count, WakeAlarmStepPlanner.defaultStepCount)

        var offsets: [Int] = []
        for trigger in triggers {
            guard case .significant(let reference, let offsetMinutes, let weekdays) = trigger.schedule else {
                XCTFail("Expected significant-time trigger, got \(trigger.schedule)")
                return
            }
            XCTAssertEqual(reference, .sunrise)
            XCTAssertEqual(Set(weekdays ?? []), Set(WeekdaySchedule.weekdays.weekdayNumbers))
            offsets.append(offsetMinutes)
        }

        // 30-minute ramp ending at sunrise - 15: first step fires 45 minutes
        // before sunrise, the wake step exactly at the configured offset.
        XCTAssertEqual(offsets.min(), -45)
        XCTAssertEqual(offsets.max(), -15)
        XCTAssertEqual(Set(offsets).count, offsets.count, "Each step needs a distinct solar offset")

        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        XCTAssertFalse(bindings.isEmpty)
        XCTAssertTrue(bindings.allSatisfy { $0.scheduledTime == nil })
    }

    func testSyncAlarm_CustomStepCount_UsesExactNumberOfScenesAndTriggers() async throws {
        let alarm = WakeAlarm(
            name: "Dense Light Alarm",
            wakeTimeSeconds: 7 * 3600,
            durationMinutes: 20,
            stepCount: 20,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .weekdays, validationState: .needsSync)

        try await generationService.syncAlarm(alarm, schedule: .weekdays)

        XCTAssertEqual(controller.upsertActionSetCallCount, 20)
        XCTAssertEqual(controller.upsertScheduledTriggerCallCount, 20)
    }

    // MARK: - VAL-CROSS-001: Automation generation uses the redistributed plan

    func testSyncAlarm_DenseRamp_AutomationBrightnessMatchesPlannerOutput() async throws {
        // Arrange - Dense fixture: 20 steps with 0-100 brightness range
        // Use .never schedule for 1:1 binding-to-step comparison
        let alarm = WakeAlarm(
            name: "Dense Parity Test Alarm",
            wakeTimeSeconds: futureWakeTime,
            durationMinutes: 25,
            stepCount: 20,
            gradientCurve: .linear,  // Linear for predictable brightness distribution
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

        // Get the planner output for comparison
        let plannerSteps = WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount)

        // Act - Generate automation
        try await generationService.syncAlarm(alarm, schedule: .never)

        // Assert - Compare automation bindings brightness with planner output
        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        XCTAssertEqual(bindings.count, 20, "Should have 20 bindings for 20 steps")

        // Sort bindings by step number and compare brightness with planner
        let sortedBindings = bindings.sorted { $0.stepNumber < $1.stepNumber }
        for (index, binding) in sortedBindings.enumerated() {
            let plannerBrightness = plannerSteps[index].brightness
            XCTAssertEqual(binding.brightness, plannerBrightness,
                        "Binding step \(index) brightness (\(binding.brightness)) should match planner (\(plannerBrightness))")
        }
    }

    func testSyncAlarm_DenseRamp_AutomationPreservesEndpointBrightness() async throws {
        // Arrange - Alarm with specific start/target brightness endpoints
        // Use .never schedule for 1:1 binding-to-step comparison (VAL-CROSS-001)
        let alarm = WakeAlarm(
            name: "Endpoint Parity Test",
            wakeTimeSeconds: futureWakeTime,
            durationMinutes: 20,
            stepCount: 15,
            gradientCurve: .easeInOut,
            colorMode: .brightnessOnly,
            startBrightness: 15,
            targetBrightness: 85,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

        // Get planner output
        let plannerSteps = WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount)

        // Act
        try await generationService.syncAlarm(alarm, schedule: .never)

        // Assert - Verify endpoints in automation match planner and configured values
        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        let sortedBindings = bindings.sorted { $0.stepNumber < $1.stepNumber }

        // First binding should match start brightness
        XCTAssertEqual(sortedBindings.first?.brightness, 15,
                      "First automation binding should match configured start brightness (15)")
        XCTAssertEqual(sortedBindings.first?.brightness, plannerSteps.first?.brightness,
                      "First automation binding should match planner output")

        // Last binding should match target brightness
        XCTAssertEqual(sortedBindings.last?.brightness, 85,
                      "Last automation binding should match configured target brightness (85)")
        XCTAssertEqual(sortedBindings.last?.brightness, plannerSteps.last?.brightness,
                      "Last automation binding should match planner output")
    }

    func testSyncAlarm_DenseRamp_AutomationStepCountMatchesPlanner() async throws {
        // Arrange - Dense fixture with custom step count
        // Use .never schedule for 1:1 binding-to-step comparison (VAL-CROSS-001)
        let alarm = WakeAlarm(
            name: "Step Count Parity Test",
            wakeTimeSeconds: futureWakeTime,
            durationMinutes: 24,
            stepCount: 24,  // Maximum density
            gradientCurve: .linear,
            colorMode: .brightnessOnly,
            startBrightness: 0,
            targetBrightness: 100,
            isEnabled: true,
            selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
            homeIdentifier: "test-home-uuid-001"
        )
        try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

        // Get planner step count
        let plannerSteps = WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount)
        XCTAssertEqual(plannerSteps.count, 24, "Planner should produce 24 steps")

        // Act
        try await generationService.syncAlarm(alarm, schedule: .never)

        // Assert - Automation bindings count should match planner step count
        let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
        XCTAssertEqual(bindings.count, plannerSteps.count,
                      "Automation binding count (\(bindings.count)) should match planner step count (\(plannerSteps.count))")

        // Also verify action sets created match step count
        XCTAssertEqual(controller.upsertActionSetCallCount, plannerSteps.count,
                      "Action set count should match planner step count")
    }

    func testSyncAlarm_WithDifferentStepCounts_AutomationParityMaintained() async throws {
        // Test various step counts to ensure parity is maintained across different densities
        let testCases = [
            (stepCount: 5, duration: 10),
            (stepCount: 10, duration: 15),
            (stepCount: 15, duration: 20),
            (stepCount: 20, duration: 25)
        ]

        for testCase in testCases {
            // Create fresh services for each test case
            let testController = MockHomeKitController.seededTestHome()
            let testService = AutomationGenerationService(
                homeKitController: testController,
                modelContainer: modelContainer,
                alarmRepository: repository
            )

            let alarm = WakeAlarm(
                name: "Parity Test \(testCase.stepCount) Steps",
                wakeTimeSeconds: futureWakeTime,
                durationMinutes: testCase.duration,
                stepCount: testCase.stepCount,
                gradientCurve: .linear,
                colorMode: .brightnessOnly,
                startBrightness: 0,
                targetBrightness: 100,
                isEnabled: true,
                selectedAccessoryIdentifiers: ["test-accessory-living-room-001"],
                homeIdentifier: "test-home-uuid-001"
            )

            try await repository.saveAlarm(alarm, schedule: .never, validationState: .needsSync)

            // Get planner output
            let plannerSteps = WakeAlarmStepPlanner.planSteps(for: alarm, stepCount: alarm.stepCount)

            // Generate automation
            try await testService.syncAlarm(alarm, schedule: .never)

            // Verify parity
            let bindings = await AutomationBindingService(modelContainer: modelContainer).bindingsForAlarm(alarm.id)
            XCTAssertEqual(bindings.count, testCase.stepCount,
                        "Step count \(testCase.stepCount): binding count should match")
            XCTAssertEqual(plannerSteps.count, testCase.stepCount,
                        "Step count \(testCase.stepCount): planner steps should match requested count")

            // Clean up for next iteration
            try await testService.removeAutomations(for: alarm, markDisabled: false)
        }
    }
}
