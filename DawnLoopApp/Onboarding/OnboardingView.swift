import SwiftUI

struct OnboardingView: View {
    @Environment(AppEnvironment.self) private var environment
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        let current = environment.onboardingState.currentScreen
        return VStack(spacing: 12) {
            HStack {
                Button("Back", systemImage: "chevron.left", action: goToPreviousScreen)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .opacity(current == .welcome ? 0 : 1)
                    .disabled(current == .welcome)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(OnboardingScreen.allCases, id: \.self) { screen in
                        Capsule()
                            .fill(Color.primary.opacity(screen == current ? 1 : 0.35))
                            .frame(width: screen == current ? 24 : 7, height: 7)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Page \(current.rawValue + 1) of \(OnboardingScreen.allCases.count)")
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 22)
            TabView(selection: currentScreenBinding) {
                ForEach(OnboardingScreen.allCases, id: \.self) { screen in
                    OnboardingScreenView(screen: screen).tag(screen)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            PrimaryButton(title: current.primaryAction, action: advanceToNextScreen)
                .frame(maxWidth: 550)
                .padding(.horizontal, 28)
                .padding(.bottom, 22)
        }
        .background {
            MorningSky()
                .scaleEffect(reduceMotion ? 1 : 1 + CGFloat(current.rawValue) * 0.05)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.52),
                        .init(color: Theme.Colors.canvas.opacity(0.8), location: 0.74),
                        .init(color: Theme.Colors.canvas, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea()
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: current)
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
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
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
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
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
                VStack(alignment: .leading, spacing: 12) {
                    Text(screen.title)
                        .font(.system(.largeTitle, weight: .bold))
                        .tracking(-0.9)
                        .accessibilityAddTraits(.isHeader)
                    Text(screen.description)
                        .font(.body)
                        .lineSpacing(4)
                        .foregroundStyle(.primary.opacity(0.84))
                }
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: Theme.Colors.canvas.opacity(0.75), radius: 6)
                .padding(.horizontal, 30)
                .padding(.bottom, 18)
                .frame(maxWidth: 600, minHeight: geometry.size.height, alignment: .bottomLeading)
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
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.largeTitle.bold())
                .tracking(-0.9)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 144)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            MorningSky()
                .padding(.horizontal, -28)
                .padding(.top, -200)
                .padding(.bottom, 55)
        }
    }
}

struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Theme.Gradients.warmGlow, in: Capsule())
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
