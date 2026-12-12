import SwiftData
import Foundation

/// Represents a single step in the wake alarm plan
/// Contains the target values for a specific point in time
struct WakeAlarmStep: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let brightness: Int
    let colorTemperature: Int?
    let hue: Int?
    let saturation: Int?

    init(
        id: UUID = UUID(),
        timestamp: Date,
        brightness: Int,
        colorTemperature: Int? = nil,
        hue: Int? = nil,
        saturation: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.brightness = brightness
        self.colorTemperature = colorTemperature
        self.hue = hue
        self.saturation = saturation
    }

    /// Whether this step includes color temperature
    var hasColorTemperature: Bool {
        colorTemperature != nil
    }

    /// Whether this step includes full color (hue/saturation)
    var hasFullColor: Bool {
        hue != nil && saturation != nil
    }
}

/// The gradient curve function for interpolation
enum GradientFunction {
    case linear
    case easeIn
    case easeOut
    case easeInOut

    /// Apply the curve function to a normalized value (0.0 - 1.0)
    func apply(_ t: Double) -> Double {
        switch self {
        case .linear:
            return t
        case .easeIn:
            return t * t
        case .easeOut:
            return 1 - (1 - t) * (1 - t)
        case .easeInOut:
            if t < 0.5 {
                return 2 * t * t
            } else {
                return 1 - pow(-2 * t + 2, 2) / 2
            }
        }
    }
}

/// Pure step-planning engine for wake alarms
/// Converts alarm settings into discrete brightness and color steps (VAL-AUTO-001)
struct WakeAlarmStepPlanner {
    /// Default number of steps for the sunrise transition
    static let defaultStepCount = 10
    static let maxConfigurableStepCount = 30

    /// Warm white fallback (~2700K) used when a plan degrades to color temperature
    /// but the alarm has no configured warmth value. Within the editor's 153-454 range.
    static let fallbackWarmColorTemperature = 370

    static func maxStepCount(forDurationMinutes durationMinutes: Int) -> Int {
        max(1, min(durationMinutes, maxConfigurableStepCount))
    }

    /// Plan steps for an alarm configuration
    /// - Parameters:
    ///   - wakeTime: The target wake time
    ///   - durationMinutes: Duration of the sunrise ramp
    ///   - curve: The gradient curve to use
    ///   - startBrightness: Starting brightness (0-100)
    ///   - targetBrightness: Target brightness (0-100)
    ///   - targetColorTemperature: Optional target color temperature
    ///   - targetHue: Optional target hue
    ///   - targetSaturation: Optional target saturation
    ///   - stepCount: Number of discrete steps
    /// - Returns: Array of ordered steps with timestamps and target values
    static func planSteps(
        wakeTime: Date,
        durationMinutes: Int,
        curve: GradientCurve,
        startBrightness: Int = 0,
        targetBrightness: Int = 100,
        targetColorTemperature: Int? = nil,
        targetHue: Int? = nil,
        targetSaturation: Int? = nil,
        stepCount: Int = defaultStepCount
    ) -> [WakeAlarmStep] {
        guard stepCount > 0 else { return [] }

        let calendar = Calendar.current
        let curveFunction = GradientFunction.from(curve)

        var steps: [WakeAlarmStep] = []

        // Calculate the start time
        guard let startTime = calendar.date(
            byAdding: .minute,
            value: -durationMinutes,
            to: wakeTime
        ) else {
            return []
        }

        // Total duration in seconds
        let totalSeconds = Double(durationMinutes * 60)

        for stepIndex in 0..<stepCount {
            // Normalized position in the transition (0.0 to 1.0)
            let t = if stepCount == 1 {
                1.0
            } else {
                Double(stepIndex) / Double(stepCount - 1)
            }

            // Apply the gradient curve to values only; step times are evenly spaced in wall-clock
            // time so perceived brightness vs elapsed time matches the selected curve (not curved twice).
            let curvedT = curveFunction.apply(t)

            // Calculate timestamp for this step (linear in normalized ramp progress)
            let secondsOffset = t * totalSeconds
            guard let timestamp = calendar.date(
                byAdding: .second,
                value: Int(secondsOffset),
                to: startTime
            ) else {
                continue
            }

            // Interpolate brightness
            let brightness = Int(
                Double(startBrightness) + curvedT * Double(targetBrightness - startBrightness)
            )

            // Interpolate color values if provided
            let colorTemp = targetColorTemperature.map { temp in
                // For color temperature, we typically want a fixed target
                // But we could interpolate from a warm "night" temp to the target
                temp
            }

            let hue = targetHue.map { h in
                // Hue could also be interpolated if we had a start hue
                h
            }

            let saturation = targetSaturation.map { s in
                // Saturation could be interpolated (start dim, end at target)
                Int(Double(s) * curvedT)
            }

            let step = WakeAlarmStep(
                timestamp: timestamp,
                brightness: max(0, min(100, brightness)),
                colorTemperature: colorTemp,
                hue: hue,
                saturation: saturation
            )

            steps.append(step)
        }

        return steps
    }

    /// Plan steps specifically for an alarm model
    static func planSteps(
        for alarm: WakeAlarm, stepCount: Int = defaultStepCount, wakeTime: Date? = nil
    ) -> [WakeAlarmStep] {
        // Home manages Adaptive Lighting. A manual color write can turn it
        // off, even when it came from an older alarm configuration.
        let leaveColorAlone = alarm.colorMode == .adaptiveLighting || alarm.colorMode == .brightnessOnly
        return planSteps(
            wakeTime: wakeTime ?? alarm.wakeTimeDate(),
            durationMinutes: alarm.durationMinutes,
            curve: alarm.gradientCurve,
            startBrightness: alarm.startBrightness,
            targetBrightness: alarm.targetBrightness,
            targetColorTemperature: leaveColorAlone ? nil : alarm.targetColorTemperature,
            targetHue: leaveColorAlone ? nil : alarm.targetHue,
            targetSaturation: leaveColorAlone ? nil : alarm.targetSaturation,
            stepCount: stepCount
        )
    }

    /// Preview and HomeKit both keep the original brightness curve when a one-time
    /// clock alarm is saved mid-ramp. Past steps are omitted after minute rounding.
    static func scheduledPlan(
        for alarm: WakeAlarm,
        capabilities: [AccessoryCapability],
        schedule: WeekdaySchedule,
        now: Date
    ) -> (preview: CapabilityAwarePlan, stepNumbers: [Int])? {
        let wakeTime: Date
        if alarm.timeReference == .clock {
            let record = WakeAlarmSchedule(alarmId: alarm.id, weekdaySchedule: schedule)
            guard let date = record.nextOccurrence(after: now, wakeTimeSeconds: alarm.wakeTimeSeconds)
            else { return nil }
            wakeTime = date
        } else {
            wakeTime = alarm.wakeTimeDate(baseDate: now)
        }

        var plan = planSteps(
            for: alarm, capabilities: capabilities, stepCount: alarm.stepCount, wakeTime: wakeTime
        )
        guard alarm.timeReference == .clock && !schedule.isRepeating else {
            return (plan, Array(plan.steps.indices))
        }
        let stepNumbers = plan.futureStepNumbers(after: now)
        plan.steps = stepNumbers.map { plan.steps[$0] }
        return (plan, stepNumbers)
    }

    /// Plan steps with capability-aware degradation
    /// Adapts the plan based on accessory capabilities (VAL-AUTO-002, VAL-AUTO-003, VAL-AUTO-004)
    static func planSteps(
        for alarm: WakeAlarm,
        capabilities: [AccessoryCapability],
        stepCount: Int = defaultStepCount,
        wakeTime: Date? = nil
    ) -> CapabilityAwarePlan {
        let fullPlan = planSteps(for: alarm, stepCount: stepCount, wakeTime: wakeTime)

        // Determine which accessories can use which features
        let canUseColorTemp = capabilities.contains { $0.supportsColorTemperature }
        let allSupportColorTemp = !capabilities.isEmpty && capabilities.allSatisfy { $0.supportsColorTemperature }
        let allSupportFullColor = !capabilities.isEmpty && capabilities.allSatisfy { $0.supportsHueSaturation }

        // Adjust plan based on color mode and capabilities
        let adjustedSteps: [WakeAlarmStep]
        let degradation: PlanDegradation

        switch alarm.colorMode {
        case .brightnessOnly, .adaptiveLighting:
            adjustedSteps = fullPlan
            degradation = .none

        case .colorTemperature:
            if canUseColorTemp {
                // Lights that support warmth keep it (with a warm fallback when no value
                // was configured); brightness-only lights simply skip the warmth write.
                adjustedSteps = fullPlan.map { step in
                    WakeAlarmStep(
                        timestamp: step.timestamp,
                        brightness: step.brightness,
                        colorTemperature: step.colorTemperature ?? fallbackWarmColorTemperature,
                        hue: nil,
                        saturation: nil
                    )
                }
                degradation = allSupportColorTemp ? .none : .colorTemperatureUnavailable
            } else {
                // Degrade to brightness-only for all accessories
                adjustedSteps = fullPlan.map { step in
                    WakeAlarmStep(
                        timestamp: step.timestamp,
                        brightness: step.brightness,
                        colorTemperature: nil,
                        hue: nil,
                        saturation: nil
                    )
                }
                degradation = .colorTemperatureUnavailable
            }

        case .fullColor:
            if allSupportFullColor {
                adjustedSteps = fullPlan
                degradation = .none
            } else if canUseColorTemp || capabilities.contains(where: { $0.supportsHueSaturation }) {
                // Keep hue/saturation for lights that can show color and add a warm
                // fallback so tunable-white lights really do get "warm light instead
                // of color" - per-accessory capability gating picks the right writes.
                adjustedSteps = fullPlan.map { step in
                    WakeAlarmStep(
                        timestamp: step.timestamp,
                        brightness: step.brightness,
                        colorTemperature: canUseColorTemp ? (step.colorTemperature ?? fallbackWarmColorTemperature) : nil,
                        hue: step.hue,
                        saturation: step.saturation
                    )
                }
                degradation = .fullColorUnavailable
            } else {
                // Degrade to brightness-only
                adjustedSteps = fullPlan.map { step in
                    WakeAlarmStep(
                        timestamp: step.timestamp,
                        brightness: step.brightness,
                        colorTemperature: nil,
                        hue: nil,
                        saturation: nil
                    )
                }
                degradation = .fullColorAndTemperatureUnavailable
            }
        }

        return CapabilityAwarePlan(
            steps: adjustedSteps,
            degradation: degradation,
            brightnessOnlyCount: capabilities.filter { $0 == .brightnessOnly }.count,
            tunableWhiteCount: capabilities.filter { $0 == .tunableWhite }.count,
            fullColorCount: capabilities.filter { $0.supportsHueSaturation }.count
        )
    }
}

/// Represents how the plan was degraded for mixed capabilities
enum PlanDegradation: Equatable, Sendable {
    case none
    case colorTemperatureUnavailable
    case fullColorUnavailable
    case fullColorAndTemperatureUnavailable

    var requiresExplanation: Bool {
        self != .none
    }

    var explanation: String? {
        switch self {
        case .none:
            return nil
        case .colorTemperatureUnavailable:
            return "Some lights will use brightness only."
        case .fullColorUnavailable:
            return "Some lights will use warm light instead of color."
        case .fullColorAndTemperatureUnavailable:
            return "Some lights will use brightness only."
        }
    }
}

/// A capability-aware step plan with degradation information
struct CapabilityAwarePlan: Equatable, Sendable {
    var steps: [WakeAlarmStep]
    let degradation: PlanDegradation
    let brightnessOnlyCount: Int
    let tunableWhiteCount: Int
    let fullColorCount: Int

    /// HomeKit matches local clock components. During the repeated hour in fall,
    /// an elapsed clock time can occur in the middle of the original ramp.
    func futureStepNumbers(after now: Date, calendar: Calendar = .current) -> [Int] {
        steps.indices.filter { steps[$0].timestamp.roundedToMinute(calendar: calendar) > now }
    }

    var totalAccessoryCount: Int {
        brightnessOnlyCount + tunableWhiteCount + fullColorCount
    }

    var hasMixedCapabilities: Bool {
        (brightnessOnlyCount > 0 ? 1 : 0) +
        (tunableWhiteCount > 0 ? 1 : 0) +
        (fullColorCount > 0 ? 1 : 0) > 1
    }
}

extension GradientFunction {
    static func from(_ curve: GradientCurve) -> GradientFunction {
        switch curve {
        case .linear:
            return .linear
        case .easeIn:
            return .easeIn
        case .easeOut:
            return .easeOut
        case .easeInOut:
            return .easeInOut
        }
    }
}
