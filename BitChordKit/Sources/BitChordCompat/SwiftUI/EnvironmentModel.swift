import SwiftUI

// iOS 15 has no `@Environment(Model.self)` / `.environment(model)` (those take an `Observable`
// object, iOS 17+). Models are stored in one environment dictionary keyed by their static type,
// which is how the iOS 17 API keys them too, so injection and lookup behave the same.

private struct ModelStoreKey: EnvironmentKey {
    static let defaultValue: [ObjectIdentifier: AnyObject] = [:]
}

extension EnvironmentValues {
    fileprivate var modelStore: [ObjectIdentifier: AnyObject] {
        get { self[ModelStoreKey.self] }
        set { self[ModelStoreKey.self] = newValue }
    }
}

/// Reads a model injected with ``SwiftUI/View/environmentModel(_:)``; traps when none was injected,
/// as `@Environment(Model.self)` does.
@propertyWrapper
public struct EnvironmentModel<Model: AnyObject>: DynamicProperty {
    @Environment(\.modelStore) private var store

    public init(_ type: Model.Type) {}

    public var wrappedValue: Model {
        guard let model = store[ObjectIdentifier(Model.self)] as? Model else {
            fatalError("No \(Model.self) in the environment: inject it with .environmentModel(_:).")
        }
        return model
    }
}

/// Like ``EnvironmentModel`` for a model that may be absent (`@Environment(Model.self) var x: Model?`).
@propertyWrapper
public struct EnvironmentModelIfPresent<Model: AnyObject>: DynamicProperty {
    @Environment(\.modelStore) private var store

    public init(_ type: Model.Type) {}

    public var wrappedValue: Model? { store[ObjectIdentifier(Model.self)] as? Model }
}

public extension View {
    /// `.environment(model)` for iOS 15: makes `model` readable by `@EnvironmentModel(Model.self)`
    /// below this view. A nil model removes an outer one, as the iOS 17 form does.
    func environmentModel<Model: AnyObject>(_ model: Model?) -> some View {
        transformEnvironment(\.modelStore) { store in
            if let model {
                store[ObjectIdentifier(Model.self)] = model
            } else {
                store.removeValue(forKey: ObjectIdentifier(Model.self))
            }
        }
    }
}
