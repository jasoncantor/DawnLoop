import SwiftUI

struct AlarmEditorView: View {
    @Bindable var state: AlarmEditorState
    let isSaving: Bool
    let saveProgress: Double
    let saveProgressMessage: String
    let onSave: () -> Void
    let onCancel: () -> Void

    @State private var choosingLights = false

    var body: some View {
        let previewRefreshState = PreviewRefreshState(state: state)
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    WakeScheduleControls(state: state)
                    lights
                    ramp
                    color
                    Divider()
                    Toggle("Enabled", isOn: $state.isEnabled)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 42)
                .frame(maxWidth: 620)
            }
            .frame(maxWidth: .infinity)
            .background {
                Theme.Colors.canvas.ignoresSafeArea()
                RadialGradient(colors: [Theme.Colors.sunriseOrange.opacity(0.17), .clear],
                               center: .top, startRadius: 0, endRadius: 360)
                    .ignoresSafeArea()
            }
            .disabled(isSaving)
            .onChange(of: previewRefreshState, initial: true) { _, _ in
                state.regeneratePreview()
            }
            .navigationTitle(state.isEditing ? "Edit Alarm" : "New Alarm")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                    }
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // Validate before saving (VAL-ALARM-001)
                        if state.validate() {
                            onSave()
                        }
                    }
                    .font(Theme.Typography.body.weight(.semibold))
                    .disabled(isSaving || state.validation.hasErrors)
                }
            }
            .tint(Theme.Colors.primary)
            .interactiveDismissDisabled(isSaving)
            .overlay {
                if isSaving {
                    ZStack {
                        Color.black.opacity(0.12)
                            .ignoresSafeArea()

                        VStack(spacing: Theme.Spacing.medium) {
                            ProgressView(value: saveProgress, total: 1)
                                .progressViewStyle(.linear)
                                .tint(Theme.Colors.primary)
                            Text("\(Int((saveProgress * 100).rounded()))%")
                                .font(Theme.Typography.bodyBold)
                                .foregroundStyle(Theme.Colors.textPrimary)
                            Text(saveProgressMessage)
                                .font(Theme.Typography.footnote)
                                .foregroundStyle(Theme.Colors.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(Theme.Spacing.xLarge)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.large)
                                .fill(Theme.Colors.surface)
                        )
                        .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 6)
                        .padding(.horizontal, Theme.Spacing.xxLarge)
                    }
                }
            }
        }
    }

    private var lights: some View {
        let selected = state.availableAccessories.filter { state.selectedAccessoryIds.contains($0.homeKitIdentifier) }
        let summary = selected.isEmpty ? "Choose lights" : selected.map(\.name).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                choosingLights = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "lightbulb.fill").foregroundStyle(Theme.Colors.highlight)
                    Text("Lights").font(.headline)
                    Spacer()
                    Text(summary).lineLimit(1).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 58)
                .background(Theme.Colors.panel, in: RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityIdentifier("chooseAlarmLights")
            .sheet(isPresented: $choosingLights) {
                NavigationStack {
                    ScrollView {
                        lightChoices.padding(20)
                    }
                    .background(Theme.Colors.canvas.ignoresSafeArea())
                    .navigationTitle("Lights")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { choosingLights = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            if let error = state.validation.accessoryError {
                ValidationErrorMessage(message: error)
            }
            if let error = state.validation.invalidatedAccessoryError {
                EditorCallout(message: error, systemImage: "exclamationmark.triangle.fill", tint: Theme.Colors.sunriseOrange)
            }
        }
    }

    private var lightChoices: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.availableAccessories.isEmpty {
                Text("No lights available")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textTertiary)
            } else {
                ForEach(state.availableAccessories) { accessory in
                    AccessoryRow(
                        accessory: accessory,
                        isSelected: state.selectedAccessoryIds.contains(accessory.homeKitIdentifier),
                        showRoom: true,
                        onToggle: {
                            state.selectedAccessoryIds.formSymmetricDifference([accessory.homeKitIdentifier])
                        }
                    )
                }
            }
        }
    }

    private var ramp: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Light ramp").font(.title2.bold())
                Spacer()
                Picker("Gradient", selection: $state.gradientCurve) {
                    ForEach(GradientCurve.allCases, id: \.self) { curve in
                        Text(curve.displayName)
                            .tag(curve)
                    }
                }
                .pickerStyle(.menu)
            }
            if let first = state.previewSteps.first, let last = state.previewSteps.last {
                VStack(spacing: 12) {
                    LightRamp(steps: state.previewSteps)
                        .frame(height: 94)
                    HStack {
                        if state.previewSteps.count > 1 {
                            if state.timeReference == .clock {
                                Text("\(first.timestamp.roundedToMinute(), style: .time) · \(first.brightness)%")
                            } else {
                                Text("\(state.durationMinutes) min early · \(first.brightness)%")
                            }
                        }
                        Spacer()
                        if state.timeReference == .clock {
                            Text("\(last.timestamp, style: .time) · \(last.brightness)%")
                        } else {
                            Text("Wake-up · \(last.brightness)%")
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.highlight)
                }
                .padding(18)
                .background(Theme.Colors.panel, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityElement(children: .combine)
                if let explanation = state.previewDegradationExplanation {
                    EditorCallout(message: explanation, systemImage: "info.circle", tint: Theme.Colors.highlight)
                }
            } else {
                Text(previewHint).font(.footnote).foregroundStyle(.secondary)
            }

            Stepper(
                value: $state.durationMinutes,
                in: 1...120,
                step: 1
            ) {
                HStack {
                    Text("Duration")
                        .font(Theme.Typography.body)
                    Spacer()
                    Text("\(state.durationMinutes) min")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            if let error = state.validation.durationError {
                ValidationErrorMessage(message: error)
            }
            if state.stepCount > 1 {
                EditorSliderRow(
                    title: "Start Brightness",
                    valueText: "\(state.startBrightness)%",
                    value: .init(
                        get: { Double(state.startBrightness) },
                        set: { state.startBrightness = Int($0) }
                    ),
                    bounds: 0...100
                )
            }

            EditorSliderRow(
                title: "Target Brightness",
                valueText: "\(state.targetBrightness)%",
                value: .init(
                    get: { Double(state.targetBrightness) },
                    set: { state.targetBrightness = Int($0) }
                ),
                bounds: 0...100
            )

            if let error = state.validation.brightnessError {
                ValidationErrorMessage(message: error)
            }
            Stepper(
                value: $state.stepCount,
                in: 1...state.maxStepCount
            ) {
                HStack {
                    Text("Steps")
                        .font(Theme.Typography.body)
                    Spacer()
                    Text("\(state.stepCount)")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }

            Text(state.stepCount == 1 ? "Lights switch directly to the target at wake-up." : state.stepDensityDescription)
                .font(Theme.Typography.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    private var previewHint: String {
        if state.alarmName.isEmpty { return "Add an alarm name to see the preview." }
        if state.selectedAccessoryIds.isEmpty { return "Select a light to see the preview." }
        return "Preview unavailable. Check the alarm settings."
    }

    private var color: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Color").font(.title2.bold())
                Spacer()
                Picker("Color Mode", selection: $state.colorMode) {
                    ForEach(AlarmColorMode.allCases, id: \.self) { mode in
                        Text(mode.displayName)
                            .tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("alarmColorMode")
            }
            if state.colorMode == .adaptiveLighting {
                if !state.selectedAccessoryIds.isEmpty && !state.canShowColorTemperature {
                    EditorCallout(
                        message: "These lights only receive brightness changes. Choose a light with adjustable warmth to use Adaptive Lighting.",
                        systemImage: "info.circle",
                        tint: Theme.Colors.textSecondary
                    )
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Follow Apple Home", systemImage: "sun.max.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.Colors.highlight)
                        Text("Turn on Adaptive Lighting for each supported light in the Home app. Apple Home adjusts warmth throughout the day as DawnLoop raises brightness.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("[Set up Adaptive Lighting](https://support.apple.com/guide/iphone/control-accessories-iph0a717a8fd/ios)")
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Theme.Colors.panel, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            // Color temperature controls - only show if capability supports it (VAL-ALARM-002)
            if state.colorMode == .colorTemperature && state.canShowColorTemperature {
                EditorSliderRow(
                    title: "Warmth",
                    valueText: "\(state.targetColorTemperature ?? AlarmEditorState.defaultColorTemperature) mireds",
                    value: .init(
                        get: { Double(state.targetColorTemperature ?? AlarmEditorState.defaultColorTemperature) },
                        set: { state.targetColorTemperature = Int($0) }
                    ),
                    bounds: 153...454
                )
                .padding(.top, Theme.Spacing.small)
            }

            // Full color controls - only show if capability supports it (VAL-ALARM-002)
            if state.colorMode == .fullColor && state.canShowFullColor {
                VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                    EditorSliderRow(
                        title: "Hue",
                        valueText: "\(state.targetHue ?? AlarmEditorState.defaultHue)°",
                        value: .init(
                            get: { Double(state.targetHue ?? AlarmEditorState.defaultHue) },
                            set: { state.targetHue = Int($0) }
                        ),
                        bounds: 0...360
                    )

                    EditorSliderRow(
                        title: "Saturation",
                        valueText: "\(state.targetSaturation ?? AlarmEditorState.defaultSaturation)%",
                        value: .init(
                            get: { Double(state.targetSaturation ?? AlarmEditorState.defaultSaturation) },
                            set: { state.targetSaturation = Int($0) }
                        ),
                        bounds: 0...100
                    )
                }
                .padding(.top, Theme.Spacing.small)
            }

            // Show degradation explanation for mixed capabilities (VAL-ALARM-002)
            if let explanation = state.degradationExplanation {
                EditorCallout(
                    message: explanation,
                    systemImage: "info.circle.fill",
                    tint: Theme.Colors.textSecondary
                )
                .padding(.top, Theme.Spacing.small)
            }

            // Show message when color mode isn't supported by any selected accessory (VAL-ALARM-002)
            if state.colorMode != .brightnessOnly && !state.selectedAccessoryIds.isEmpty {
                if !state.canShowColorTemperature && state.colorMode == .colorTemperature {
                    EditorCallout(
                        message: "None of your selected lights support color temperature. They'll use brightness only.",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Theme.Colors.sunriseOrange
                    )
                    .padding(.top, Theme.Spacing.small)
                } else if !state.canShowFullColor && state.colorMode == .fullColor {
                    EditorCallout(
                        message: "None of your selected lights support full color. They'll fall back to available features.",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Theme.Colors.sunriseOrange
                    )
                    .padding(.top, Theme.Spacing.small)
                }
            }

            if let error = state.validation.colorError {
                ValidationErrorMessage(message: error)
            }
        }
    }
}

private struct WakeScheduleControls: View {
    @Bindable var state: AlarmEditorState
    @State private var choosingTime = false
    @FocusState private var naming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Image(systemName: "pencil.line").foregroundStyle(.secondary)
                TextField("Alarm Name", text: $state.alarmName)
                    .focused($naming)
                    .submitLabel(.done)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Theme.Colors.panel, in: Capsule())
            if let error = state.validation.nameError {
                ValidationErrorMessage(message: error)
            }

            HStack(spacing: 4) {
                ForEach(AlarmTimeReference.allCases, id: \.self) { reference in
                    let selected = state.timeReference == reference
                    Button {
                        naming = false
                        state.timeReference = reference
                    } label: {
                        Label(reference.displayName, systemImage: symbol(for: reference))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Theme.Colors.highlight : .secondary)
                            .background(Theme.Colors.panel.opacity(selected ? 1 : 0), in: Capsule())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)

            if state.timeReference == .clock {
                Button {
                    naming = false
                    choosingTime = true
                } label: {
                    VStack(spacing: 2) {
                        WakeTime(date: state.wakeTime, size: 76)
                        Label("Change time", systemImage: "clock.arrow.2.circlepath")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.Colors.highlight)
                    }
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityIdentifier("changeWakeTime")
                .sheet(isPresented: $choosingTime) {
                    VStack {
                        DatePicker("Time", selection: $state.wakeTime, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                        Button("Done") { choosingTime = false }
                            .buttonStyle(.glassProminent)
                            .tint(Theme.Colors.primary)
                    }
                    .presentationDetents([.height(300)])
                }
            } else {
                VStack(spacing: 12) {
                    Stepper(value: $state.timeOffsetMinutes, in: -180...180, step: 5) {
                        Text(WakeAlarm.displayText(for: state.timeReference, offsetMinutes: state.timeOffsetMinutes))
                            .font(.system(.title, design: .rounded, weight: .semibold))
                    }
                    Text("Apple Home follows the local \(state.timeReference.displayName.lowercased()) time each day.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 110)
            }
            Divider().padding(.top, 6)
            HStack(spacing: 8) {
                ForEach(AlarmRepeatPreset.allCases, id: \.self) { preset in
                    let selected = state.repeatPreset == preset
                    Button(preset.title) {
                        naming = false
                        state.setRepeatPreset(preset)
                    }
                    .foregroundStyle(selected ? Theme.Colors.highlight : .secondary)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            HStack(spacing: 4) {
                ForEach(WeekdaySchedule.Weekday.allCases, id: \.self) { day in
                    let selected = state.repeatSchedule.contains(day)
                    Button {
                        naming = false
                        state.toggleRepeatDay(day)
                    } label: {
                        Text(day.shortTitle)
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Theme.Colors.ink : .primary)
                            .background(selected ? Theme.Colors.morningGold : .primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(day.displayName)
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: state.repeatSchedule)
            if let error = state.validation.repeatError {
                ValidationErrorMessage(message: error)
            }
        }
        .padding(.top, 12)
    }

    private func symbol(for reference: AlarmTimeReference) -> String {
        switch reference {
        case .clock: "clock"
        case .sunrise: "sunrise"
        case .sunset: "sunset"
        }
    }
}

private struct EditorSliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>

    init(
        title: String,
        valueText: String,
        value: Binding<Double>,
        bounds: ClosedRange<Double>
    ) {
        self.title = title
        self.valueText = valueText
        self._value = value
        self.bounds = bounds
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)

                Spacer(minLength: Theme.Spacing.medium)

                Text(valueText)
                    .font(Theme.Typography.bodyBold)
                    .foregroundStyle(Theme.Colors.highlight)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Slider(value: $value, in: bounds, step: 1)
                .tint(Theme.Colors.primary)
        }
        .padding(.vertical, Theme.Spacing.xSmall)
    }
}

private struct EditorCallout: View {
    let message: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.small) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 18)

            Text(message)
                .font(Theme.Typography.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .fill(tint.opacity(0.10))
        )
    }
}

private struct PreviewRefreshState: Equatable {
    let alarmName: String
    let repeatPreset: AlarmRepeatPreset
    let repeatSchedule: WeekdaySchedule
    let wakeTime: Date
    let timeReference: AlarmTimeReference
    let timeOffsetMinutes: Int
    let durationMinutes: Int
    let stepCount: Int
    let startBrightness: Int
    let targetBrightness: Int
    let gradientCurve: GradientCurve
    let colorMode: AlarmColorMode
    let targetColorTemperature: Int?
    let targetHue: Int?
    let targetSaturation: Int?
    let selectedAccessoryIds: Set<String>

    @MainActor
    init(state: AlarmEditorState) {
        alarmName = state.alarmName
        repeatPreset = state.repeatPreset
        repeatSchedule = state.repeatSchedule
        wakeTime = state.wakeTime
        timeReference = state.timeReference
        timeOffsetMinutes = state.timeOffsetMinutes
        durationMinutes = state.durationMinutes
        stepCount = state.stepCount
        startBrightness = state.startBrightness
        targetBrightness = state.targetBrightness
        gradientCurve = state.gradientCurve
        colorMode = state.colorMode
        targetColorTemperature = state.targetColorTemperature
        targetHue = state.targetHue
        targetSaturation = state.targetSaturation
        selectedAccessoryIds = state.selectedAccessoryIds
    }
}

// MARK: - Supporting Views

struct ValidationErrorMessage: View {
    let message: String

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(Theme.Typography.footnote)
                .foregroundStyle(.red)
        }
        .padding(.vertical, Theme.Spacing.small)
    }
}

// MARK: - Previews

#Preview("New Alarm") {
    AlarmEditorView(
        state: AlarmEditorState.previewState(),
        isSaving: false,
        saveProgress: 0,
        saveProgressMessage: "Saving alarm...",
        onSave: {},
        onCancel: {}
    )
}

#Preview("Edit Alarm") {
    let state = AlarmEditorState.previewState()
    state.editingAlarmId = UUID()
    return AlarmEditorView(
        state: state,
        isSaving: false,
        saveProgress: 0,
        saveProgressMessage: "Saving alarm...",
        onSave: {},
        onCancel: {}
    )
}
