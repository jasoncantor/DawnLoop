import Foundation
import SwiftData

/// Protocol for accessory discovery operations - enables mocking in tests
protocol AccessoryDiscoveryServiceProtocol {
    func discoverAccessories(in home: HomeSnapshot) async -> AccessoryDiscoveryResult
    func clearDiscoveredAccessories() async
    func selectedAccessories() async -> [AccessoryViewModel]
    /// Returns the saved selection, or nil if the light could not be updated.
    @discardableResult func toggleAccessorySelection(_ accessoryId: String) async -> Bool?
}

/// Service responsible for discovering and managing compatible accessories
/// Handles filtering, room grouping, and selection state
@MainActor
final class AccessoryDiscoveryService: AccessoryDiscoveryServiceProtocol {
    private let adapter: any HomeKitAdapterProtocol
    private let modelContainer: ModelContainer
    
    init(
        adapter: any HomeKitAdapterProtocol,
        modelContainer: ModelContainer
    ) {
        self.adapter = adapter
        self.modelContainer = modelContainer
    }
    
    /// Discovers compatible accessories in the given home and groups them by room
    /// Replaces previous accessory results only after a successful fetch
    func discoverAccessories(in home: HomeSnapshot) async -> AccessoryDiscoveryResult {
        let compatibleAccessories = await adapter.fetchCompatibleAccessories(in: home.id)

        // Don't wipe the persisted references (and the user's selections with them)
        // on an empty fetch - that's usually HomeKit still loading, not a home that
        // genuinely lost all of its lights.
        guard !compatibleAccessories.isEmpty else {
            return .noCompatibleAccessories
        }

        // Carry selection state over for accessories that are still present
        let previouslySelectedIDs = await selectedAccessoryIDs()

        // Build room groups
        let groups = await buildRoomGroups(
            accessories: compatibleAccessories,
            in: home,
            selectedIDs: previouslySelectedIDs
        )

        // Replace stale results with the fresh fetch in one atomic save (VAL-HOME-006)
        do {
            try replaceDiscoveredAccessories(
                with: compatibleAccessories,
                in: home,
                selectedIDs: previouslySelectedIDs
            )
            return .success(groups: groups)
        } catch {
            return .error(error)
        }
    }
    
    /// Clears all discovered accessory references
    /// Used when switching homes to prevent stale results (VAL-HOME-006)
    func clearDiscoveredAccessories() async {
        let context = ModelContext(modelContainer)
        
        do {
            let descriptor = FetchDescriptor<AccessoryReference>()
            let existing = try context.fetch(descriptor)
            
            for reference in existing {
                context.delete(reference)
            }
            
            try context.save()
        } catch {
            DawnLoopLogger.persistence.error("Could not clear accessory references: \(error.localizedDescription)")
        }
    }
    
    /// Returns currently selected accessories
    func selectedAccessories() async -> [AccessoryViewModel] {
        let context = ModelContext(modelContainer)
        
        do {
            var descriptor = FetchDescriptor<AccessoryReference>()
            descriptor.predicate = #Predicate { $0.isSelected }
            let selected = try context.fetch(descriptor)
            
            return selected.map { AccessoryViewModel(from: $0) }
        } catch {
            DawnLoopLogger.persistence.error("Could not fetch selected accessories: \(error.localizedDescription)")
            return []
        }
    }
    
    /// Toggles selection state for an accessory
    @discardableResult
    func toggleAccessorySelection(_ accessoryId: String) async -> Bool? {
        let context = ModelContext(modelContainer)
        
        do {
            var descriptor = FetchDescriptor<AccessoryReference>()
            descriptor.predicate = #Predicate { $0.homeKitIdentifier == accessoryId }
            
            if let reference = try context.fetch(descriptor).first {
                reference.isSelected.toggle()
                reference.updatedAt = Date()
                try context.save()
                return reference.isSelected
            }
        } catch {
            DawnLoopLogger.persistence.error("Could not toggle accessory selection: \(error.localizedDescription)")
        }
        return nil
    }
    
    // MARK: - Private Helpers
    
    private func selectedAccessoryIDs() async -> Set<String> {
        let context = ModelContext(modelContainer)

        do {
            var descriptor = FetchDescriptor<AccessoryReference>()
            descriptor.predicate = #Predicate { $0.isSelected }
            return Set(try context.fetch(descriptor).map(\.homeKitIdentifier))
        } catch {
            return []
        }
    }

    private func buildRoomGroups(
        accessories: [AccessorySnapshot],
        in home: HomeSnapshot,
        selectedIDs: Set<String> = []
    ) async -> [RoomAccessoryGroup] {
        let viewModels = accessories.map { accessory in
            AccessoryViewModel(
                id: accessory.id,
                homeKitIdentifier: accessory.id,
                name: accessory.name,
                roomName: accessory.roomName,
                capability: accessory.capability,
                isSelected: selectedIDs.contains(accessory.id),
                isReachable: accessory.isReachable
            )
        }
        
        // Group by room
        let grouped = Dictionary(grouping: viewModels) { $0.roomName }
        
        // Sort rooms: named rooms first (alphabetically), then unassigned
        let sortedGroups = grouped.sorted { a, b in
            let aEmpty = a.key.isEmpty
            let bEmpty = b.key.isEmpty
            
            if aEmpty && !bEmpty { return false }
            if !aEmpty && bEmpty { return true }
            return a.key < b.key
        }
        
        return sortedGroups.map { RoomAccessoryGroup(roomName: $0.key, accessories: $0.value) }
    }
    
    private func replaceDiscoveredAccessories(
        with accessories: [AccessorySnapshot],
        in home: HomeSnapshot,
        selectedIDs: Set<String> = []
    ) throws {
        // Delete and re-insert in a single context/save so a failure can't leave
        // the store wiped without the replacement rows.
        let context = ModelContext(modelContainer)

        do {
            let existing = try context.fetch(FetchDescriptor<AccessoryReference>())
            existing.forEach(context.delete)

            for accessory in accessories {
                let reference = AccessoryReference(
                    homeKitIdentifier: accessory.id,
                    name: accessory.name,
                    homeIdentifier: home.id,
                    roomName: accessory.roomName,
                    capability: accessory.capability,
                    isSelected: selectedIDs.contains(accessory.id)
                )

                context.insert(reference)
            }

            try context.save()
        } catch {
            DawnLoopLogger.persistence.error("Could not persist accessory references: \(error.localizedDescription)")
            throw error
        }
    }
}

/// Actor-based mock implementation for testing
final class MockAccessoryDiscoveryService: AccessoryDiscoveryServiceProtocol {
    var mockResult: AccessoryDiscoveryResult?
    var mockSelectedAccessories: [AccessoryViewModel] = []
    var cleared = false
    
    func setMockResult(_ result: AccessoryDiscoveryResult) {
        self.mockResult = result
    }
    
    func setMockSelectedAccessories(_ accessories: [AccessoryViewModel]) {
        self.mockSelectedAccessories = accessories
    }
    
    func discoverAccessories(in home: HomeSnapshot) async -> AccessoryDiscoveryResult {
        // Clear stale results (VAL-HOME-006)
        await clearDiscoveredAccessories()
        return mockResult ?? .noCompatibleAccessories
    }
    
    func clearDiscoveredAccessories() async {
        cleared = true
    }
    
    func selectedAccessories() async -> [AccessoryViewModel] {
        return mockSelectedAccessories
    }
    
    @discardableResult
    func toggleAccessorySelection(_ accessoryId: String) async -> Bool? {
        guard let index = mockSelectedAccessories.firstIndex(where: { $0.homeKitIdentifier == accessoryId }) else {
            return nil
        }
        mockSelectedAccessories[index].isSelected.toggle()
        return mockSelectedAccessories[index].isSelected
    }
}
