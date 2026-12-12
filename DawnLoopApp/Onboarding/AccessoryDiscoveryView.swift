import SwiftUI
import HomeKit

/// View for discovering and selecting compatible accessories grouped by room
/// Shows room-grouped accessories for the active home only (VAL-HOME-003)
struct AccessoryDiscoveryView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var roomGroups: [RoomAccessoryGroup] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedCount = 0
    @State private var isUpdating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SetupHeader(title: "Select Your Lights", detail: "Choose default lights for new alarms. You can change them for each alarm.")
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let errorMessage {
                    Text(errorMessage)
                    Button("Try Again") { Task { await loadAccessories() } }
                } else if roomGroups.isEmpty {
                    Text("No Compatible Lights").font(Theme.Typography.headline)
                    Text("No lights with brightness control were found in this home.")
                    Button("Check Again") { Task { await loadAccessories() } }
                } else {
                    ForEach(roomGroups) { group in
                        RoomSection(group: group) { id in
                            Task { await toggleAccessory(id) }
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                HStack {
                    Button("Switch Home") { environment.onboardingState.moveToHomeSelection() }
                    Spacer()
                    Text("\(selectedCount) \(selectedCount == 1 ? "light" : "lights") selected")
                        .foregroundStyle(.secondary)
                }
                .font(Theme.Typography.callout)
                .frame(minHeight: 36)
                if !roomGroups.isEmpty && errorMessage == nil {
                    PrimaryButton(title: selectedCount > 0 ? "Continue" : "Skip for Now") {
                        environment.onboardingState.completeOnboarding()
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
        }
        .background(Theme.Gradients.appBackground.ignoresSafeArea())
        .tint(Theme.Colors.primary)
        .disabled(isUpdating)
        .task { await loadAccessories() }
    }

    private func loadAccessories() async {
        isLoading = true
        errorMessage = nil
        
        // Get active home
        let homeResult = await environment.homeSelectionService.activeHome()
        
        switch homeResult {
        case .success(let home):
            let result = await environment.accessoryDiscoveryService.discoverAccessories(in: home)
            
            switch result {
            case .success(let groups):
                roomGroups = groups
                updateSelectedCount()
            case .noCompatibleAccessories:
                roomGroups = []
            case .homeNotFound:
                errorMessage = "Home not found. Please select a home again."
            case .error(let error):
                errorMessage = error.localizedDescription
            }
            
        case .notFound, .noSelection:
            errorMessage = "Please select a home first."
        case .error(let error):
            errorMessage = error.userFacingMessage
        }
        
        isLoading = false
    }
    
    private func toggleAccessory(_ accessoryId: String) async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        guard let selected = await environment.accessoryDiscoveryService.toggleAccessorySelection(accessoryId) else {
            errorMessage = "Couldn’t save your lights. Reload this home and try again."
            return
        }
        
        // Update local state to reflect change
        for groupIndex in roomGroups.indices {
            for accessoryIndex in roomGroups[groupIndex].accessories.indices {
                if roomGroups[groupIndex].accessories[accessoryIndex].homeKitIdentifier == accessoryId {
                    roomGroups[groupIndex].accessories[accessoryIndex].isSelected = selected
                }
            }
        }
        
        updateSelectedCount()
    }
    
    private func updateSelectedCount() {
        selectedCount = roomGroups.reduce(0) { count, group in
            count + group.accessories.filter(\.isSelected).count
        }
    }
}

/// Section view for a room and its accessories
struct RoomSection: View {
    let group: RoomAccessoryGroup
    let onToggle: (String) -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            // Room header
            HStack {
                Text(group.roomName)
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                
                if group.hasSelection {
                    Text("(\(group.selectedCount) selected)")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.primary)
                }
                
                Spacer()
            }
            
            // Accessories in room
            VStack(spacing: Theme.Spacing.small) {
                ForEach(group.accessories) { accessory in
                    AccessoryRow(accessory: accessory) {
                        onToggle(accessory.homeKitIdentifier)
                    }
                }
            }
        }
    }
}

/// Row view for a single accessory
struct AccessoryRow: View {
    let accessory: AccessoryViewModel
    let onToggle: () -> Void
    
    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: Theme.Spacing.medium) {
                // Selection indicator
                ZStack {
                    Circle()
                        .stroke(accessory.isSelected ? Theme.Colors.sunriseOrange : Theme.Colors.textTertiary, lineWidth: 2)
                        .frame(width: 24, height: 24)

                    if accessory.isSelected {
                        Circle()
                            .fill(Theme.Colors.sunriseOrange)
                            .frame(width: 16, height: 16)

                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }

                // Accessory icon
                Image(systemName: iconForCapability(accessory.capability))
                    .font(.system(size: 20))
                    .foregroundStyle(accessory.isSelected ? Theme.Colors.sunriseOrange : Theme.Colors.textSecondary)
                    .frame(width: 32)
                
                // Accessory info
                VStack(alignment: .leading, spacing: 2) {
                    Text(accessory.name)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    
                    Text(accessory.capability.displayName)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                
                Spacer()
                
                // Reachability indicator
                if !accessory.isReachable {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.Colors.warning)
                }
            }
            .padding(Theme.Spacing.medium)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .fill(
                        accessory.isSelected
                            ? Theme.Colors.sunriseOrange.opacity(0.10)
                            : Theme.Colors.elevatedSurface
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .stroke(
                        accessory.isSelected ? Theme.Colors.sunriseOrange.opacity(0.30) : Theme.Colors.hairline,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(PressableButtonStyle())
    }
    
    private func iconForCapability(_ capability: AccessoryCapability) -> String {
        switch capability {
        case .rgbOnly, .fullColor:
            return "lightbulb.fill"
        case .tunableWhite:
            return "lightbulb.2.fill"
        case .brightnessOnly:
            return "lightbulb"
        case .unsupported:
            return "lightbulb.slash"
        }
    }
}

/// Empty state view with action
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void
    
    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Image(systemName: icon)
                .font(.system(size: 50))
                .foregroundStyle(Theme.Colors.textSecondary)
            
            VStack(spacing: Theme.Spacing.small) {
                Text(title)
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                
                Text(message)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Theme.Spacing.large)
            
            Button(action: action) {
                Text(actionTitle)
                    .font(Theme.Typography.bodyBold)
                    .foregroundStyle(Theme.Colors.primary)
                    .padding(.horizontal, Theme.Spacing.large)
                    .padding(.vertical, Theme.Spacing.small)
                    .background(
                        Capsule()
                            .stroke(Theme.Colors.primary, lineWidth: 1)
                    )
            }
        }
    }
}

// MARK: - Preview

#Preview("Room Grouped Accessories") {
    AccessoryDiscoveryView()
        .environment(AppEnvironment())
}
