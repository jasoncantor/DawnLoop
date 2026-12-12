import Foundation
import SwiftUI
import SwiftData

/// Validation state for the alarm editor form
/// Tracks field-level validation errors to support VAL-ALARM-001
struct AlarmEditorValidationState: Equatable, Sendable {
    var nameError: String?
    var repeatError: String?
    var accessoryError: String?
    var brightnessError: String?
    var durationError: String?
    var colorError: String?
    var invalidatedAccessoryError: String?

    var hasErrors: Bool {
        nameError != nil ||
        repeatError != nil ||
        accessoryError != nil ||
        brightnessError != nil ||
        durationError != nil ||
        colorError != nil ||
        invalidatedAccessoryError != nil
    }

    var isValid: Bool {
        !hasErrors
    }

    static let empty = AlarmEditorValidationState()

    /// Returns all error messages as an array
    var allErrors: [String] {
        var errors: [String] = []
        if let error = nameError { errors.append(error) }
        if let error = repeatError { errors.append(error) }
        if let error = accessoryError { errors.append(error) }
        if let error = brightnessError { errors.append(error) }
        if let error = durationError { errors.append(error) }
        if let error = colorError { errors.append(error) }
        if let error = invalidatedAccessoryError { errors.append(error) }
        return errors
    }
}

enum AlarmRepeatPreset: CaseIterable, Hashable, Sendable {
    case once
    case weekdays
    case everyDay
    case custom

    init(schedule: WeekdaySchedule) {
        if schedule == .never {
            self = .once
        } else if schedule == .weekdays {
            self = .weekdays
        } else if schedule == .everyDay {
            self = .everyDay
        } else {
            self = .custom
        }
    }

    var title: String {
        switch self {
        case .once: return "Once"
        case .weekdays: return "Weekdays"
        case .everyDay: return "Daily"
        case .custom: return "Custom"
        }
    }
}

/// Represents the editable state of an alarm in the editor
/// Preserves user inputs even when validation fails (VAL-ALARM-001)
@Observable
@MainActor
final class AlarmEditorState {
    // MARK: - Form Fields

    var alarmName: String = "" {
        didSet { clearValidationError(for: \.alarmName) }
    }

    var wakeTime: Date = Date() {
        didSet { clearValidationError(for: \.wakeTime) }
    }

    // The solar offset is preserved while switching the time basis so flipping
    // through Clock and back doesn't silently wipe it; clock alarms ignore the
    // offset and WakeAlarm zeroes it at save time.
    var timeReference: AlarmTimeReference = .clock {
        didSet { clearValidationError(for: \.timeReference) }
    }

    var timeOffsetMinutes: Int = 0 {
        didSet { clearValidationError(for: \.timeOffsetMinutes) }
    }

    var durationMinutes: Int = 30 {
        didSet {
            clampStepCount()
            clearValidationError(for: \.durationMinutes)
        }
    }

    var stepCount: Int = WakeAlarmStepPlanner.defaultStepCount {
        didSet {
            clampStepCount()
            clearValidationError(for: \.stepCount)
        }
    }

    var gradientCurve: GradientCurve = .easeInOut {
        didSet { clearValidationError(for: \.gradientCurve) }
    }

    var colorMode: AlarmColorMode = .brightnessOnly {
        didSet {
            applyColorModeDefaults()
            clearValidationError(for: \.colorMode)
        }
    }

    var startBrightness: Int = 0 {
        didSet { clearValidationError(for: \.startBrightness) }
    }

    var targetBrightness: Int = 100 {
        didSet { clearValidationError(for: \.targetBrightness) }
    }

    var targetColorTemperature: Int? = nil {
        didSet { clearValidationError(for: \.targetColorTemperature) }
    }

    var targetHue: Int? = nil {
        didSet { clearValidationError(for: \.targetHue) }
    }

    var targetSaturation: Int? = nil {
        didSet { clearValidationError(for: \.targetSaturation) }
    }

    var selectedAccessoryIds: Set<String> = [] {
        didSet { clearValidationError(for: \.selectedAccessoryIds) }
    }

    var repeatPreset: AlarmRepeatPreset = .once {
        didSet { validation.repeatError = repeatError }
    }

    var repeatSchedule: WeekdaySchedule = .never {
        didSet { validation.repeatError = repeatError }
    }

    private var repeatError: String? {
        repeatPreset == .custom && !repeatSchedule.isRepeating
            ? "Choose at least one repeat day or select Once." : nil
    }

    var isEnabled: Bool = true

    /// Defaults committed to state when a color mode is chosen so the values the
    /// sliders display are the values that validate and save.
    static let defaultColorTemperature = 300
    static let defaultHue = 30
    static let defaultSaturation = 80

    /// Commits the displayed defaults for the active color mode into state.
    /// Without this, validation demands values the UI shows but never set,
    /// making Warm Light and Full Color alarms unsaveable.
    private func applyColorModeDefaults() {
        switch colorMode {
        case .brightnessOnly, .adaptiveLighting:
            break
        case .colorTemperature:
            if targetColorTemperature == nil {
                targetColorTemperature = Self.defaultColorTemperature
            }
        case .fullColor:
            if targetHue == nil {
                targetHue = Self.defaultHue
            }
            if targetSaturation == nil {
                targetSaturation = Self.defaultSaturation
            }
        }
    }

    /// Color targets restricted to the active mode. Values from a previously chosen
    /// mode stay editable in the form but never leak into the saved alarm or preview.
    var sanitizedColorTargets: (colorTemperature: Int?, hue: Int?, saturation: Int?) {
        switch colorMode {
        case .brightnessOnly, .adaptiveLighting:
            return (nil, nil, nil)
        case .colorTemperature:
            return (targetColorTemperature, nil, nil)
        case .fullColor:
            return (nil, targetHue, targetSaturation)
        }
    }

    var maxStepCount: Int {
        WakeAlarmStepPlanner.maxStepCount(forDurationMinutes: durationMinutes)
    }

    var stepDensityDescription: String {
        let minutesPerStep = Double(durationMinutes) / Double(max(stepCount - 1, 1))
        if minutesPerStep <= 1.05 {
            return "About 1 step per minute"
        }
        return String(format: "About 1 step every %.1f minutes", minutesPerStep)
    }

    // MARK: - Validation State

    var validation = AlarmEditorValidationState.empty

    // MARK: - Editor Mode

    var editingAlarmId: UUID?
    var isEditing: Bool { editingAlarmId != nil }

    // MARK: - Accessory State

    var availableAccessories: [AccessoryViewModel] = []
    var invalidatedAccessoryIds: Set<String> = []

    // MARK: - Capability Detection

    var selectedCapabilities: [AccessoryCapability] {
        availableAccessories
            .filter { selectedAccessoryIds.contains($0.homeKitIdentifier) }
            .map { $0.capability }
    }

    var canShowColorTemperature: Bool {
        // Show if at least one selected accessory supports color temperature (VAL-ALARM-002)
        selectedCapabilities.contains { $0.supportsColorTemperature }
    }

    var canShowFullColor: Bool {
        // Show if at least one selected accessory supports hue/saturation (VAL-ALARM-002)
        selectedCapabilities.contains { $0.supportsHueSaturation }
    }

    var hasMixedCapabilities: Bool {
        Set(selectedCapabilities).count > 1
    }

    var degradationExplanation: String? {
        guard hasMixedCapabilities else { return nil }

        let caps = selectedCapabilities
        let hasBrightnessOnly = caps.contains { $0 == .brightnessOnly }
        let hasTunableWhite = caps.contains { $0 == .tunableWhite }

        switch colorMode {
        case .brightnessOnly, .adaptiveLighting:
            return nil
        case .colorTemperature:
            if caps.contains(where: { !$0.supportsColorTemperature }) {
                return "Some lights will use brightness only."
            }
            return nil
        case .fullColor:
            if hasBrightnessOnly && hasTunableWhite {
                return "Some lights will use brightness or warm light instead of full color."
            } else if hasBrightnessOnly {
                return "Some lights will use brightness only."
            } else if hasTunableWhite {
                return "Some lights will use warm light instead of full color."
            }
            return nil
        }
    }

    // MARK: - Validation

    private func makeValidationState() -> AlarmEditorValidationState {
        var newValidation = AlarmEditorValidationState()
        newValidation.repeatError = repeatError

        // Validate name
        if alarmName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            newValidation.nameError = "Alarm name is required"
        } else if alarmName.count > 50 {
            newValidation.nameError = "Alarm name must be 50 characters or less"
        }

        // Validate accessory selection
        if selectedAccessoryIds.isEmpty {
            newValidation.accessoryError = "Select at least one light"
        }

        // Validate invalidated accessories (VAL-ALARM-008)
        if !invalidatedAccessoryIds.isEmpty {
            let count = invalidatedAccessoryIds.count
            newValidation.invalidatedAccessoryError = count == 1
                ? "One previously selected light is no longer available. Please reselect."
                : "\(count) previously selected lights are no longer available. Please reselect."
        }

        // Validate brightness values
        if startBrightness < 0 || startBrightness > 100 {
            newValidation.brightnessError = "Start brightness must be between 0 and 100"
        } else if targetBrightness < 0 || targetBrightness > 100 {
            newValidation.brightnessError = "Target brightness must be between 0 and 100"
        } else if stepCount == 1 && targetBrightness == 0 {
            newValidation.brightnessError = "Target brightness must be at least 1%"
        } else if stepCount > 1 && startBrightness >= targetBrightness {
            newValidation.brightnessError = "Target brightness must be higher than start brightness"
        }

        // Validate duration
        if durationMinutes < 1 {
            newValidation.durationError = "Duration must be at least 1 minute"
        } else if durationMinutes > 120 {
            newValidation.durationError = "Duration must be 2 hours or less"
        }

        // Validate color values based on mode
        switch colorMode {
        case .colorTemperature:
            if let temp = targetColorTemperature {
                // Color temperature in mireds typically ranges from 153 (6500K) to 454 (2200K)
                if temp < 153 || temp > 454 {
                    newValidation.colorError = "Color temperature must be between 153 and 454 mireds"
                }
            } else {
                newValidation.colorError = "Color temperature is required for this mode"
            }

        case .fullColor:
            var hueError: String?
            if let hue = targetHue {
                if hue < 0 || hue > 360 {
                    hueError = "Hue must be between 0 and 360"
                }
            } else {
                hueError = "Hue is required for full color mode"
            }

            var saturationError: String?
            if let sat = targetSaturation {
                if sat < 0 || sat > 100 {
                    saturationError = "Saturation must be between 0 and 100"
                }
            } else {
                saturationError = "Saturation is required for full color mode"
            }

            let colorMessages = [hueError, saturationError].compactMap(\.self)
            if !colorMessages.isEmpty {
                newValidation.colorError = colorMessages.joined(separator: "; ")
            }

        case .brightnessOnly, .adaptiveLighting:
            break
        }

        return newValidation
    }

    /// Validates the form and returns whether it's valid
    /// Preserves entered values even when validation fails (VAL-ALARM-001)
    func validate() -> Bool {
        let newValidation = makeValidationState()
        validation = newValidation
        return newValidation.isValid
    }

    /// Clears validation error for a specific field when it changes
    private func clearValidationError<T>(for keyPath: KeyPath<AlarmEditorState, T>) {
        switch keyPath {
        case \.alarmName:
            if validation.nameError != nil {
                validation.nameError = nil
            }
        case \.selectedAccessoryIds:
            if validation.accessoryError != nil || validation.invalidatedAccessoryError != nil {
                validation.accessoryError = nil
                invalidatedAccessoryIds.removeAll()
                validation.invalidatedAccessoryError = nil
            }
        case \.startBrightness, \.targetBrightness, \.stepCount:
            if validation.brightnessError != nil {
                validation.brightnessError = nil
            }
        case \.durationMinutes:
            if validation.durationError != nil {
                validation.durationError = nil
            }
        case \.colorMode, \.targetColorTemperature, \.targetHue, \.targetSaturation:
            if validation.colorError != nil {
                validation.colorError = nil
            }
        default:
            break
        }
    }

    private func clampStepCount() {
        let clamped = min(max(stepCount, 1), maxStepCount)
        if stepCount != clamped {
            stepCount = clamped
        }
    }

    // MARK: - Initialization

    init() {
        // Set default wake time to 7:00 AM
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        components.hour = 7
        components.minute = 0
        components.second = 0
        self.wakeTime = calendar.date(from: components) ?? Date()
    }

    // MARK: - Load/Save

    /// Loads an existing alarm into the editor state
    /// Checks for invalidated accessories (VAL-ALARM-008)
    func load(
        alarm: WakeAlarm,
        availableAccessories: [AccessoryViewModel],
        schedule: WeekdaySchedule = .never
    ) {
        self.editingAlarmId = alarm.id
        self.alarmName = alarm.name
        self.durationMinutes = alarm.durationMinutes
        self.gradientCurve = alarm.gradientCurve
        self.colorMode = alarm.colorMode
        self.startBrightness = alarm.startBrightness
        self.targetBrightness = alarm.targetBrightness
        self.targetColorTemperature = alarm.targetColorTemperature
        self.targetHue = alarm.targetHue
        self.targetSaturation = alarm.targetSaturation
        self.isEnabled = alarm.isEnabled
        self.repeatSchedule = schedule
        self.repeatPreset = AlarmRepeatPreset(schedule: schedule)
        self.availableAccessories = availableAccessories
        self.timeReference = alarm.timeReference
        self.timeOffsetMinutes = alarm.timeOffsetMinutes
        self.stepCount = alarm.stepCount

        // Set wake time
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        let hours = alarm.wakeTimeSeconds / 3600
        let minutes = (alarm.wakeTimeSeconds % 3600) / 60
        components.hour = hours
        components.minute = minutes
        components.second = 0
        self.wakeTime = calendar.date(from: components) ?? Date()

        // Check for invalidated accessories (VAL-ALARM-008)
        let availableIds = Set(availableAccessories.map { $0.homeKitIdentifier })
        let storedIds = alarm.selectedAccessoryIdentifiers

        // Only pre-select accessories that are still valid
        let validSelectedIds = Set(storedIds).intersection(availableIds)
        self.selectedAccessoryIds = validSelectedIds
        self.invalidatedAccessoryIds = Set(storedIds).subtracting(availableIds)

        // Older alarms may have a color mode without committed values
        applyColorModeDefaults()

        // Run validation to show invalidated accessory warnings
        _ = validate()
    }

    /// Creates a new alarm from the current editor state
    func createAlarm() -> WakeAlarm? {
        guard validate() else { return nil }

        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute], from: wakeTime)
        let wakeTimeSeconds = (components.hour ?? 7) * 3600 + (components.minute ?? 0) * 60
        let colorTargets = sanitizedColorTargets

        return WakeAlarm(
            id: editingAlarmId ?? UUID(),
            name: alarmName.trimmingCharacters(in: .whitespacesAndNewlines),
            wakeTimeSeconds: wakeTimeSeconds,
            timeReference: timeReference,
            timeOffsetMinutes: timeOffsetMinutes,
            durationMinutes: durationMinutes,
            stepCount: stepCount,
            gradientCurve: gradientCurve,
            colorMode: colorMode,
            startBrightness: startBrightness,
            targetBrightness: targetBrightness,
            targetColorTemperature: colorTargets.colorTemperature,
            targetHue: colorTargets.hue,
            targetSaturation: colorTargets.saturation,
            isEnabled: isEnabled,
            selectedAccessoryIdentifiers: Array(selectedAccessoryIds),
            homeIdentifier: nil // Set by caller
        )
    }

    /// Resets the editor to default state
    func reset() {
        self.editingAlarmId = nil
        self.alarmName = ""
        self.durationMinutes = 30
        self.timeReference = .clock
        self.timeOffsetMinutes = 0
        self.stepCount = WakeAlarmStepPlanner.defaultStepCount
        self.gradientCurve = .easeInOut
        self.colorMode = .brightnessOnly
        self.startBrightness = 0
        self.targetBrightness = 100
        self.targetColorTemperature = nil
        self.targetHue = nil
        self.targetSaturation = nil
        self.isEnabled = true
        self.repeatPreset = .once
        self.repeatSchedule = .never
        self.selectedAccessoryIds = []
        self.availableAccessories = []
        self.invalidatedAccessoryIds = []
        self.validation = .empty

        // Reset wake time to 7:00 AM
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        components.hour = 7
        components.minute = 0
        components.second = 0
        self.wakeTime = calendar.date(from: components) ?? Date()

        // Clear preview on reset
        self.currentPreview = nil
    }

    // MARK: - Repeat Schedule

    func setRepeatPreset(_ preset: AlarmRepeatPreset) {
        repeatPreset = preset

        switch preset {
        case .once:
            repeatSchedule = .never
        case .weekdays:
            repeatSchedule = .weekdays
        case .everyDay:
            repeatSchedule = .everyDay
        case .custom:
            break
        }
    }

    func setRepeatSchedule(_ schedule: WeekdaySchedule) {
        repeatSchedule = schedule
        repeatPreset = AlarmRepeatPreset(schedule: schedule)
    }

    func toggleRepeatDay(_ weekday: WeekdaySchedule.Weekday) {
        repeatSchedule.toggle(weekday)

        if repeatPreset != .custom {
            repeatPreset = AlarmRepeatPreset(schedule: repeatSchedule)
        }
    }

    // MARK: - Preview Section

    /// The current preview plan based on editor inputs
    /// Only valid when the editor state passes validation (VAL-ALARM-004)
    var currentPreview: CapabilityAwarePlan?

    /// Whether the editor is in a valid state for preview generation
    /// Preview is blocked from all invalid editor states including:
    /// - Invalid brightness relationships (start >= target)
    /// - Invalid duration or color values
    /// - Invalidated accessories (VAL-ALARM-004)
    var canGeneratePreview: Bool {
        makeValidationState().isValid
    }

    /// The preview steps to display (empty if invalid state)
    var previewSteps: [WakeAlarmStep] {
        currentPreview?.steps ?? []
    }

    /// Degradation explanation from the preview plan
    var previewDegradationExplanation: String? {
        guard let currentPreview else { return nil }
        return degradationExplanation ?? currentPreview.degradation.explanation
    }

    /// Whether the preview shows mixed capability behavior
    var previewHasMixedCapabilities: Bool {
        currentPreview?.hasMixedCapabilities ?? false
    }

    // MARK: - Preview Generation

    /// Regenerates the preview plan based on current editor inputs
    /// Only generates from valid state - invalid states clear the preview (VAL-ALARM-004)
    func regeneratePreview(now: Date = Date()) {
        // Only generate preview from valid state
        guard canGeneratePreview else {
            currentPreview = nil
            return
        }

        // Get capabilities of selected accessories
        let selectedAccessories = availableAccessories.filter {
            selectedAccessoryIds.contains($0.homeKitIdentifier)
        }
        let capabilities = selectedAccessories.map { $0.capability }

        // Create a temporary alarm for planning, using the same sanitized color
        // targets as createAlarm() so preview and saved automations stay in parity
        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute], from: wakeTime)
        let wakeTimeSeconds = (components.hour ?? 7) * 3600 + (components.minute ?? 0) * 60
        let colorTargets = sanitizedColorTargets

        let tempAlarm = WakeAlarm(
            id: UUID(),
            name: alarmName,
            wakeTimeSeconds: wakeTimeSeconds,
            timeReference: timeReference,
            timeOffsetMinutes: timeOffsetMinutes,
            durationMinutes: durationMinutes,
            stepCount: stepCount,
            gradientCurve: gradientCurve,
            colorMode: colorMode,
            startBrightness: startBrightness,
            targetBrightness: targetBrightness,
            targetColorTemperature: colorTargets.colorTemperature,
            targetHue: colorTargets.hue,
            targetSaturation: colorTargets.saturation,
            isEnabled: isEnabled,
            selectedAccessoryIdentifiers: Array(selectedAccessoryIds),
            homeIdentifier: nil
        )

        // Generate capability-aware plan
        currentPreview = WakeAlarmStepPlanner.scheduledPlan(
            for: tempAlarm,
            capabilities: capabilities,
            schedule: repeatSchedule,
            now: now
        )?.preview
    }

    /// Clears the current preview
    func clearPreview() {
        currentPreview = nil
    }
}

// MARK: - Preview Support

extension AlarmEditorState {
    /// Creates a preview state with sample data
    static func previewState() -> AlarmEditorState {
        let state = AlarmEditorState()
        state.alarmName = "Morning Alarm"
        state.availableAccessories = [
            AccessoryViewModel(
                from: AccessoryReference(
                    homeKitIdentifier: "acc-1",
                    name: "Bedroom Light",
                    roomName: "Bedroom",
                    homeIdentifier: "home-1",
                    isCompatible: true
                )
            ),
            AccessoryViewModel(
                from: AccessoryReference(
                    homeKitIdentifier: "acc-2",
                    name: "Living Room Light",
                    roomName: "Living Room",
                    homeIdentifier: "home-1",
                    isCompatible: true
                )
            )
        ]
        state.selectedAccessoryIds = ["acc-1"]
        return state
    }
}
