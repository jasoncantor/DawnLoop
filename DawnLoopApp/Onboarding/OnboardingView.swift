import SwiftUI

struct OnboardingView: View {
    @Environment(AppEnvironment.self) private var environment
    
    var body: some View {
        Group {
            if environment.onboardingState.showingHomeAccessFlow {
                HomeAccessFlowView()
            } else {
                onboardingContent
            }
        }
    }
    
    private var onboardingContent: some View {
        VStack(spacing: 0) {
            // Progress indicator
            ProgressIndicator(
                currentStep: environment.onboardingState.currentScreen.rawValue + 1,
                totalSteps: OnboardingScreen.allCases.count
            )
            .padding(.top, Theme.Spacing.xLarge)
            .padding(.horizontal, Theme.Spacing.large)
            
            // Screen content
            TabView(selection: currentScreenBinding) {
                ForEach(OnboardingScreen.allCases, id: \.self) { screen in
                    OnboardingScreenView(screen: screen)
                        .tag(screen)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut(duration: 0.3), value: environment.onboardingState.currentScreen)
            
            // Bottom action area
            VStack(spacing: Theme.Spacing.medium) {
                PrimaryButton(
                    title: environment.onboardingState.currentScreen.primaryAction,
                    action: advanceToNextScreen
                )
                
                Button("Back", action: goToPreviousScreen)
                    .font(Theme.Typography.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .opacity(environment.onboardingState.currentScreen == .welcome ? 0 : 1)
                    .disabled(environment.onboardingState.currentScreen == .welcome)
            }
            .frame(maxWidth: 550)
            .padding(.horizontal, Theme.Spacing.large)
            .padding(.bottom, Theme.Spacing.xxLarge)
            .padding(.top, Theme.Spacing.large)
        }
        .background(Theme.Gradients.appBackground.ignoresSafeArea())
    }
    
    private var currentScreenBinding: Binding<OnboardingScreen> {
        Binding(
            get: { environment.onboardingState.currentScreen },
            set: { environment.onboardingState.currentScreen = $0 }
        )
    }
    
    private func advanceToNextScreen() {
        let currentIndex = environment.onboardingState.currentScreen.rawValue
        
        if currentIndex < OnboardingScreen.allCases.count - 1 {
            withAnimation(.easeInOut(duration: 0.3)) {
                environment.onboardingState.currentScreen = OnboardingScreen.allCases[currentIndex + 1]
            }
        } else {
            // Start Home access flow from final onboarding step
            environment.onboardingState.startHomeAccessFlow()
        }
    }
    
    private func goToPreviousScreen() {
        let currentIndex = environment.onboardingState.currentScreen.rawValue
        
        if currentIndex > 0 {
            withAnimation(.easeInOut(duration: 0.3)) {
                environment.onboardingState.currentScreen = OnboardingScreen.allCases[currentIndex - 1]
            }
        }
    }
}

// MARK: - Onboarding Screen Content

struct OnboardingScreenView: View {
    let screen: OnboardingScreen

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    DawnLandscape(sunPosition: 0.54, altitude: 0.58 - CGFloat(screen.rawValue) * 0.14)
                        .frame(height: min(360, max(160, geometry.size.height * 0.53)))
                        .clipShape(RoundedRectangle(cornerRadius: 32))
                        .overlay(alignment: .bottomLeading) {
                            Image(systemName: screen.iconName)
                                .font(.title)
                                .foregroundStyle(.white)
                                .padding(22)
                        }
                    VStack(spacing: 14) {
                        Text(screen.title)
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        Text(screen.description)
                            .font(Theme.Typography.body)
                            .foregroundStyle(.secondary)
                            .lineSpacing(4)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(22)
                .frame(maxWidth: 600, minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct SetupHeader: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DawnLandscape()
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .padding(.bottom, 8)
            Text(title)
                .font(Theme.Typography.title1)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(Theme.Typography.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Progress Indicator

struct ProgressIndicator: View {
    let currentStep: Int
    let totalSteps: Int
    
    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Capsule()
                    .fill(
                        index < currentStep
                            ? AnyShapeStyle(Theme.Gradients.warmGlow)
                            : AnyShapeStyle(Theme.Colors.hairline)
                    )
                    .frame(width: index < currentStep ? 24 : 8, height: 8)
                    .animation(.easeInOut(duration: 0.3), value: currentStep)
            }
        }
    }
}

// MARK: - Primary Button

struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Typography.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 56)
                .background(Theme.Gradients.primaryButton)
                .clipShape(Capsule())
                .shadow(
                    color: Theme.Colors.dawnPurple.opacity(0.30),
                    radius: 12,
                    x: 0,
                    y: 6
                )
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// Plain button style with a gentle press-down scale for tactile feedback
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Preview

#Preview("Onboarding") {
    OnboardingView()
        .environment(AppEnvironment())
}

#Preview("Main Flow") {
    MainFlowView()
        .environment(AppEnvironment())
}
