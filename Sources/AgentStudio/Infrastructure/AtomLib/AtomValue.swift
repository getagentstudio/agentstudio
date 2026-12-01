import Observation

protocol AtomValueTrivialScalar: Equatable {}

extension Bool: AtomValueTrivialScalar {}
extension Double: AtomValueTrivialScalar {}
extension Float: AtomValueTrivialScalar {}
extension Int: AtomValueTrivialScalar {}
extension String: AtomValueTrivialScalar {}

@MainActor
@Observable
package final class AtomValue<Value> {
    private let isContentEqual: (Value, Value) -> Bool
    package private(set) var value: Value

    package init(
        initialValue: Value,
        isContentEqual: @escaping (Value, Value) -> Bool
    ) {
        self.value = initialValue
        self.isContentEqual = isContentEqual
    }

    package func setValue(_ newValue: Value, mutation: AtomMutationContext) {
        mutation.assertMutable()
        guard !isContentEqual(value, newValue) else { return }
        value = newValue
        mutation.recordAcceptedChange()
    }
}

extension AtomValue where Value: AtomValueTrivialScalar {
    convenience init(initialValue: Value) {
        self.init(
            initialValue: initialValue,
            isContentEqual: { lhs, rhs in
                lhs == rhs
            })
    }
}
