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
                SetupHeader(title: "Choose Your Home", detail: "Which Apple Home has your wake-up lights?")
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
        .background(Theme.Colors.canvas.ignoresSafeArea())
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
                Image(systemName: "house.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.Colors.highlight)
                    .frame(width: 48, height: 48)
                    .background(Theme.Colors.sunriseOrange.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text(home.name).font(.headline)
                    if !home.hasConnectedHub {
                        Text("Home hub offline").foregroundStyle(Theme.Colors.warning)
                    } else {
                        HStack(spacing: 5) {
                            Text("\(home.roomCount) \(home.roomCount == 1 ? "room" : "rooms")")
                            Text("·")
                            Text("\(home.accessoryCount) \(home.accessoryCount == 1 ? "accessory" : "accessories")")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: home.isActive ? "checkmark.circle.fill" : "chevron.right")
                    .font(home.isActive ? .title2 : .footnote.bold())
                    .foregroundStyle(home.isActive ? Theme.Colors.highlight : .secondary)
            }
            .padding(18)
            .background(Theme.Colors.panel, in: RoundedRectangle(cornerRadius: 24))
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
