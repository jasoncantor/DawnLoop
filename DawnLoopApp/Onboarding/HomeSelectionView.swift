import SwiftUI
import HomeKit

/// View for selecting the active home from multiple available homes
/// Shows all homes with visible active choice (VAL-HOME-001)
struct HomeSelectionView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var homes: [HomeViewModel] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                SetupHeader(title: "Choose Your Home", detail: "Select which Apple Home to use for Light Alarms")
                if isLoading {
                    ProgressView()
                } else if let errorMessage {
                    Text(errorMessage)
                    Button("Try Again") { Task { await loadHomes() } }
                } else if homes.isEmpty {
                    Text("No Homes Available").font(Theme.Typography.headline)
                    Text("Create a home in the Apple Home app first, then return here.")
                    Button("Check Again") { Task { await loadHomes() } }
                } else {
                    ForEach(homes) { home in
                        HomeCard(home: home) {
                            Task { await selectHome(home) }
                        }
                        .disabled(!home.hasConnectedHub)
                    }
                }
                Button("Back to Alarms") { environment.onboardingState.exitHomeAccessFlow() }
                    .padding(.vertical, 10)
            }
            .padding(22)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.Gradients.appBackground.ignoresSafeArea())
        .tint(Theme.Colors.primary)
        .task { await loadHomes() }
    }

    private func loadHomes() async {
        isLoading = true
        errorMessage = nil
        homes = await environment.homeSelectionService.availableHomes()
        isLoading = false
    }

    private func selectHome(_ home: HomeViewModel) async {
        guard !isLoading else { return }
        isLoading = true
        let success = await environment.homeSelectionService.selectHome(home.homeKitIdentifier)
        
        if success {
            // Move to accessory discovery
            environment.onboardingState.moveToAccessoryDiscovery()
        } else {
            errorMessage = "Could not select home. Please try again."
            isLoading = false
        }
    }
}

/// Card view for a single home option
struct HomeCard: View {
    let home: HomeViewModel
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Theme.Spacing.medium) {
                // Home icon
                ZStack {
                    Circle()
                        .fill(
                            home.isActive
                                ? AnyShapeStyle(Theme.Gradients.warmGlow)
                                : AnyShapeStyle(Theme.Colors.surface)
                        )
                        .frame(width: 48, height: 48)

                    Image(systemName: "house.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(home.isActive ? .white : Theme.Colors.textSecondary)
                }
                
                // Home info
                VStack(alignment: .leading, spacing: 4) {
                    Text(home.name)
                        .font(Theme.Typography.bodyBold)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    if !home.hasConnectedHub {
                        Text("Home hub offline").font(Theme.Typography.footnote)
                    }
                    
                    HStack(spacing: Theme.Spacing.small) {
                        Label("\(home.roomCount) rooms", systemImage: "door.left.hand.closed")
                            .font(Theme.Typography.caption)
                        
                        Text("•")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Colors.textTertiary)
                        
                        Label("\(home.accessoryCount) accessories", systemImage: "lightbulb.fill")
                            .font(Theme.Typography.caption)
                    }
                    .foregroundStyle(Theme.Colors.textSecondary)
                }
                
                Spacer()
                
                // Selection indicator
                if home.isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(Theme.Colors.primary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            .padding(Theme.Spacing.large)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.large)
                    .fill(Theme.Colors.elevatedSurface)
                    .shadow(
                        color: home.isActive ? Theme.Colors.sunriseOrange.opacity(0.18) : Color.black.opacity(0.05),
                        radius: home.isActive ? 10 : 4,
                        x: 0,
                        y: home.isActive ? 5 : 2
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.large)
                    .stroke(
                        home.isActive ? Theme.Colors.sunriseOrange.opacity(0.35) : Theme.Colors.hairline,
                        lineWidth: home.isActive ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(PressableButtonStyle())
    }
}

// MARK: - Preview

#Preview("Multiple Homes") {
    let mockService = MockHomeSelectionService()
    
    Task {
        await mockService.setMockHomes([
            HomeViewModel(
                id: "home-1",
                homeKitIdentifier: "home-1",
                name: "My Home",
                isActive: true,
                roomCount: 4,
                accessoryCount: 12
            ),
            HomeViewModel(
                id: "home-2",
                homeKitIdentifier: "home-2",
                name: "Vacation House",
                isActive: false,
                roomCount: 3,
                accessoryCount: 8
            ),
            HomeViewModel(
                id: "home-3",
                homeKitIdentifier: "home-3",
                name: "Office",
                isActive: false,
                roomCount: 2,
                accessoryCount: 5
            )
        ])
    }
    
    return HomeSelectionView()
        .environment(AppEnvironment())
}

#Preview("Loading") {
    HomeSelectionView()
        .environment(AppEnvironment())
}
