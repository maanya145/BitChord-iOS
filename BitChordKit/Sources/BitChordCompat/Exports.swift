// BitChordCompat is the iOS 15 backport layer.
//
// It re-exports Perception (swift-perception), the backport of Observation's `@Observable`:
//   @Observable → @Perceptible, @ObservationIgnored → @PerceptionIgnored,
//   withObservationTracking → withPerceptionTracking, @Bindable → @Perception.Bindable.
// A file that declares or uses such a model must `import Perception` itself as well, so the
// macro's qualified `Perception.` names resolve.
@_exported import Perception

// NavigationBackport: NBNavigationStack, .nbNavigationDestination(for:/isPresented:/item:) stand in
// for NavigationStack and .navigationDestination (iOS 16+).
@_exported import NavigationBackport
