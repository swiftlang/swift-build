//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025-2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import SWBUtil
package import Synchronization

/// A mapping from macro declarations to corresponding macro value assignments, each of which is a linked list of macro expressions in precedence order.  At the moment it doesn’t support conditional assignments, but that functionality will be implemented soon.
public struct MacroValueAssignmentTable: Serializable, Sendable {
    /// Namespace
    public let namespace: MacroNamespace

    /// Maps macro declarations to corresponding linked lists of assignments.
    public private(set) var valueAssignments: [MacroDeclaration: MacroValueAssignment]

    private init(namespace: MacroNamespace, valueAssignments: [MacroDeclaration: MacroValueAssignment]) {
        self.namespace = namespace
        self.valueAssignments = valueAssignments
    }

    public init(namespace: MacroNamespace) {
        self.init(namespace: namespace, valueAssignments: [:])
    }

    /// Convenience initializer to create a `MacroValueAssignmentTable` from another instance (i.e., to create a copy).
    public init(copying table: MacroValueAssignmentTable) {
        self.init(namespace: table.namespace, valueAssignments: table.valueAssignments)
    }

    /// Remove all assignments for the given macro.
    public mutating func remove(_ macro: MacroDeclaration) {
        valueAssignments.removeValue(forKey: macro)
    }

    /// Adds a mapping from `macro` to the literal string `value`.
    public mutating func push(_ macro: BooleanMacroDeclaration, literal: Bool, conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralString(literal ? "YES" : "NO"), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the literal enumeration value.
    public mutating func push<T: EnumerationMacroType>(_ macro: EnumMacroDeclaration<T>, literal: T, conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralString(literal.rawValue), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the literal string `value`.
    public mutating func push(_ macro: StringMacroDeclaration, literal: String, conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralString(literal), conditions: conditions)
    }


    /// Adds a mapping from `macro` to the given literal string list `value`.
    public mutating func push(_ macro: MacroDeclaration, literal: [String], conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralStringList(literal), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the given literal string list `value`.
    public mutating func push(_ macro: StringListMacroDeclaration, literal: [String], conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralStringList(literal), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the literal string `value`.
    public mutating func push(_ macro: PathMacroDeclaration, literal: String, conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralString(literal), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the given literal string list `value`.
    public mutating func push(_ macro: PathListMacroDeclaration, literal: [String], conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralStringList(literal), conditions: conditions)
    }

    /// Adds a mapping from `macro` to the given literal string list `value`.
    public mutating func push(_ macro: PathOrderedSetMacroDeclaration, literal: [String], conditions: MacroConditionSet? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        push(macro, namespace.parseLiteralStringList(literal), conditions: conditions)
    }


    /// Adds a mapping from `macro` to `value`, inserting it ahead of any already existing assignment for the same macro.  Unless the value refers to the lower-precedence expression (using `$(inherited)` notation), any existing assignments are shadowed but not removed.
    package mutating func push(_ macro: MacroDeclaration, _ value: MacroExpression, conditions: MacroConditionSet? = nil, locationRef: InternedMacroValueAssignmentLocation? = nil) {
        assert(namespace.lookupMacroDeclaration(macro.name) === macro, "trying to push macro '\(macro)' but there is already a differently-typed declaration '\(String(describing: namespace.lookupMacroDeclaration(macro.name)))'")
        // Validate that the type of the expression is compatible with the type of the macro.
        assert(macro.type.matchesExpressionType(value), "trying to push macro '\(macro)' with an incompatibly-typed expression '\(value)'")
        valueAssignments[macro] = MacroValueAssignment(expression: value, conditions: conditions, next: valueAssignments[macro], locationRef: locationRef)
    }

    /// Adds a mapping from each of the macro-to-value mappings in `otherTable`, inserting them ahead of any already existing assignments in the receiving table.  The other table isn’t affected in any way (in particular, no reference is kept from the receiver to the other table).
    /// - parameter keepingShadowedAssignments: Keep the receiver's assignments that `otherTable` shadows, as pushing them one at a time does. Evaluation doesn't need them, but code that walks a table's assignments does.
    public mutating func pushContentsOf(_ otherTable: MacroValueAssignmentTable, keepingShadowedAssignments: Bool = false) {
        for (macro, firstAssignment) in otherTable.valueAssignments {
            valueAssignments[macro] = insertCopiesOfMacroValueAssignmentNodes(firstAssignment, inFrontOf: valueAssignments[macro], keepingShadowedAssignments: keepingShadowedAssignments)
        }
    }

    /// Looks up and returns the first (highest-precedence) macro value assignment for `macro`, if there is one.
    public func lookupMacro(_ macro: MacroDeclaration) -> MacroValueAssignment? {
        return valueAssignments[macro]
    }

    /// Looks up whether an assignment for the given macro exists.
    public func contains(_ macro: MacroDeclaration) -> Bool {
        return valueAssignments.contains(macro)
    }

    /// Returns `true` if the table contains no entries.
    public var isEmpty: Bool {
        return valueAssignments.isEmpty
    }

    public func location(of macro: MacroDeclaration) -> MacroValueAssignmentLocation? {
        return lookupMacro(macro)?.location
    }

    /// - remark: This is to handle fallback setting conditions, and is not intended to be used for any other purpose.
    public func bindConditionParameter(_ parameter: MacroConditionParameter, _ conditionValues: [String]) -> MacroValueAssignmentTable {
        return bindConditionParameter(parameter, conditionValues.map { .string($0) })
    }

    /// - remark: This is to handle fallback setting conditions, and is not intended to be used for any other purpose.
    public func bindConditionParameter(_ parameter: MacroConditionParameter, _ filter: any CustomConditionParameterCondition) -> MacroValueAssignmentTable {
        return bindConditionParameter(parameter, [.customCondition(filter)])
    }

    public protocol CustomConditionParameterCondition {
        func matches(_ condition: MacroCondition) -> Bool
    }

    private enum ConditionValue {
        case customCondition(_ custom: any CustomConditionParameterCondition)
        case string(_ string: String)

        func evaluate(_ condition: MacroCondition) -> Bool {
            switch self {
            case .customCondition(let customCondition):
                return customCondition.matches(condition)
            case .string(let string):
                return condition.evaluate(string)
            }
        }
    }

    /// Returns a new `MacroValueAssignmentTable` formed by "binding" a condition parameter to a specific value.  Assignments that are conditional on the given parameter and that match one of the given literal values will become unconditional on that parameter.  Assignments that are conditional on the given parameter and that do not match any of the given literal values will be omitted.  All other conditions will be preserved.  If none of the assignments in the receiver are conditional on the given parameter, the resulting macro assignment table will be equal to the receiver.
    /// - remark: This is to handle fallback setting conditions, and is not intended to be used for any other purpose.
    private func bindConditionParameter(_ parameter: MacroConditionParameter, _ conditionValues: [ConditionValue]) -> MacroValueAssignmentTable {
        // Refer to condition values by index. Copying one retains its string, which the threads constructing settings share.
        let isStringConditionValue = conditionValues.map { conditionValue in
            if case .string = conditionValue { return true }
            return false
        }
        var evaluationCache = [[MacroCondition: Bool]](repeating: [:], count: conditionValues.count)

        func evaluateConditionCached(conditionValueIndex index: Int, condition: MacroCondition) -> Bool {
            guard isStringConditionValue[index] else {
                return conditionValues[index].evaluate(condition)
            }
            if let cached = evaluationCache[index][condition] {
                return cached
            }
            let result = conditionValues[index].evaluate(condition)
            evaluationCache[index][condition] = result
            return result
        }

        var table = MacroValueAssignmentTable(namespace: namespace)
        // Go through the assignments
        // The `firstAssignment` is the head of a linked list of assignments, each of which might have a condition set.
        for (macro, firstAssignment) in valueAssignments {
            var effectiveConditionValueIndex: Int? = nil
            // Go through the condition values in order, returning the first one for which any condition of any of the assignments matches.
            outer: for conditionValueIndex in conditionValues.indices {
                // Iterate over the macro value assignments until we find a conditional that matches the current value.
                var nextAssignment: MacroValueAssignment? = firstAssignment
                while let assignment = nextAssignment {
                    // If the assignment is conditioned on the parameter and it matches, we have found the effective condition.
                    if let condition = assignment.conditions?[parameter], evaluateConditionCached(conditionValueIndex: conditionValueIndex, condition: condition) {
                        effectiveConditionValueIndex = conditionValueIndex
                        break outer
                    }
                    nextAssignment = assignment.next
                }
            }

            // Find the effective condition value for this macro, if there is one.
            guard let effectiveConditionValueIndex else {
                // None of the assignments are conditioned on the parameter, so there's nothing to bind for this list of assignments.
                table.valueAssignments[macro] = firstAssignment
                continue
            }

            // We only get this far if a condition value matches one of the conditions for the given parameter for at least one of the assignments.  This means that we have some actual binding to do.

            // Local function to push a chain of assignments while evaluating and binding any assignment that is conditioned on the specified parameter.
            var assignments: [MacroValueAssignment] = []
            var current: MacroValueAssignment? = firstAssignment
            while let currentAssignment = current {
                assignments.append(currentAssignment)
                current = currentAssignment.next
            }

            // Process in reverse order to ensure assignments are pushed in the same order as the original list.
            for assignment in assignments.reversed() {
                // Evaluate the condition for the parameter we're binding (if any).
                if let conditions = assignment.conditions, let condition = conditions[parameter] {
                    // Assignment is conditioned on the specified parameter; we need to evaluate it in order to decide what to do.
                    if evaluateConditionCached(conditionValueIndex: effectiveConditionValueIndex, condition: condition) == true {
                        // Condition evaluates to true, so we push an assignment with a condition set that excludes the condition.
                        let filteredConditions = conditions.conditions.filter{ $0.parameter != parameter }
                        table.push(macro, assignment.expression, conditions: filteredConditions.isEmpty ? nil : MacroConditionSet(conditions: filteredConditions), locationRef: assignment._location)
                    }
                    else {
                        // Condition evaluates to false, so we elide the assignment.
                    }
                }
                else {
                    // Assignment isn't conditioned on the specified parameter, so we just push it as-is.
                    table.push(macro, assignment.expression, conditions: assignment.conditions, locationRef: assignment._location)
                }
            }
        }
        return table
    }

    /// Dumps the contents of the receiver, including types and assignments, sorted alphabetically by macro name.
    ///
    /// To pretty-print the result of `dump()` from lldb, use:
    ///
    ///     p print(table.dump())
    public func dump() -> String {
        var result = ""
        for key in valueAssignments.keys.sorted(by: \.name) {
            result += dump(key)
        }
        return result
    }

    /// Dumps the list of assignments for a single macro in the receiver.
    public func dump(_ macro: MacroDeclaration) -> String {
        guard let value = valueAssignments[macro] else {
            return "(none)\n"
        }
        return "'\(macro.name)' := \(value.dump()) (type: \(macro.type))\n"
    }

    // MARK: Serialization

    public func serialize<T: Serializer>(to serializer: T) {
        serializer.beginAggregate(1)

        // We don't directly serialize MacroDeclarations, but rather serialize their contents "by hand" so when we deserialize we can re-use existing declarations in our namespace.
        serializer.beginAggregate(valueAssignments.count)
        // NOTE: Do *NOT* use `sorted(byKey:)` here until:
        //   <rdar://problem/49181989> Incredibly slow sort when using what appears to be a trivial Dictionary extension (esp. when using KeyPath)
        // is resolved.
        for (decl, asgn) in valueAssignments.sorted(by: { $0.0.name < $1.0.name }) {
            // Serialize the key-value pair.
            serializer.beginAggregate(2)
            // Serialize the contents of the MacroDeclaration.
            serializer.beginAggregate(2)
            serializer.serialize(decl.name)
            switch decl.type {
            case .boolean: serializer.serialize(0)
            case .string: serializer.serialize(1)
            case .stringList: serializer.serialize(2)
            case .userDefined: serializer.serialize(3)
            case .path: serializer.serialize(4)
            case .pathList: serializer.serialize(5)
            case .pathOrderedSet: serializer.serialize(6)
            }
            serializer.endAggregate()   // MacroDeclaration key
            // Serialize the MacroValueAssignment.
            serializer.serialize(asgn)
            serializer.endAggregate()   // key-value pair
        }
        serializer.endAggregate()       // valueAssignments

        serializer.endAggregate()       // the whole table
    }

    public init(from deserializer: any Deserializer) throws {
        // Get our namespace from the deserializer's delegate.
        guard let delegate = deserializer.delegate as? (any MacroValueAssignmentTableDeserializerDelegate) else { throw DeserializerError.invalidDelegate("delegate must be a MacroValueAssignmentTableDeserializerDelegate") }
        self.namespace = delegate.namespace
        self.valueAssignments = [:]

        // Deserialize the table.
        try deserializer.beginAggregate(1)

        // Iterate over all the key-value pairs.
        let count: Int = try deserializer.beginAggregate()
        for _ in 0..<count {
            // Deserialize a key-value pair.
            try deserializer.beginAggregate(2)
            // Deserialize the contents of the MacroDeclaration key.
            try deserializer.beginAggregate(2)
            let name: String = try deserializer.deserialize()
            let typeCode: Int = try deserializer.deserialize()
            // Lookup or declare the declaration in our namespace.
            let decl: MacroDeclaration
            if let aDecl = delegate.namespace.lookupMacroDeclaration(name) {
                // Check that the type of the declaration is what we expect.
                let type: MacroType
                switch typeCode {
                case 0: type = .boolean
                case 1: type = .string
                case 2: type = .stringList
                case 3: type = .userDefined
                case 4: type = .path
                case 5: type = .pathList
                case 6: type = .pathOrderedSet
                default: throw DeserializerError.deserializationFailed("Unrecognized code for MacroType for MacroDeclaration \(name): \(typeCode)")
                }
                guard aDecl.type == type else { throw DeserializerError.incorrectType("Mismatched type for MacroDeclaration \(name): expected '\(type)', found '\(aDecl.type)' from code '\(typeCode)'.") }
                decl = aDecl
            }
            else {
                // Declare the declaration using the type we deserialized.
                switch typeCode {
                case 0: decl = delegate.namespace.lookupOrDeclareMacro(BooleanMacroDeclaration.self, name)
                case 1: decl = delegate.namespace.lookupOrDeclareMacro(StringMacroDeclaration.self, name)
                case 2: decl = delegate.namespace.lookupOrDeclareMacro(StringListMacroDeclaration.self, name)
                case 3: decl = delegate.namespace.lookupOrDeclareMacro(UserDefinedMacroDeclaration.self, name)
                case 4: decl = delegate.namespace.lookupOrDeclareMacro(PathMacroDeclaration.self, name)
                case 5: decl = delegate.namespace.lookupOrDeclareMacro(PathListMacroDeclaration.self, name)
                case 6: decl = delegate.namespace.lookupOrDeclareMacro(PathOrderedSetMacroDeclaration.self, name)
                default: throw DeserializerError.deserializationFailed("Unrecognized code for MacroType for MacroDeclaration \(name): \(typeCode)")
                }
            }

            // Deserialize the MacroValueAssignment.
            let asgn: MacroValueAssignment = try deserializer.deserialize()

            // Add it to the dictionary.
            self.valueAssignments[decl] = asgn
        }
    }
}

/// A delegate which must be used to deserialize a `MacroValueAssignmentTable`.
public protocol MacroValueAssignmentTableDeserializerDelegate: DeserializerDelegate {
    /// The `MacroNamespace` to use to deserialize `MacroDeclaration`s and `MacroConditionParameter`s in a table.
    var namespace: MacroNamespace { get }
}

/// Private class that represents a single node in the linked list of values assigned to a macro in a MacroValueAssignmentTable.
public final class MacroValueAssignment: Serializable, CustomStringConvertible, Sendable {

    /// Parsed macro value expression represented by this node.
    public let expression: MacroExpression

    /// Conditions set, if any.  Unconditional values are always used, but conditionals are only used if the condition parameters evaluate to true.
    public let conditions: MacroConditionSet?

    /// Reference to the next (lower precedence) assignment in the linked list, or nil if this is the last one.
    public let next: MacroValueAssignment?

    let _location: InternedMacroValueAssignmentLocation?
    package static let macroConfigPaths = SWBMutex<OrderedSet<Path>>(OrderedSet())

    public var location: MacroValueAssignmentLocation? {
        if let _location {
            return .init(
                path: Self.macroConfigPaths.withLock { $0[_location.pathRef] },
                startLine: _location.startLine,
                endLine: _location.endLine,
                startColumn: _location.startColumn,
                endColumn: _location.endColumn
            )
        } else {
            return nil
        }
    }

    /// Initializes the macro value assignment to represent `expression`, with the next existing macro value assignment (if any).
    init(expression: MacroExpression, conditions: MacroConditionSet? = nil, next: MacroValueAssignment?, locationRef: InternedMacroValueAssignmentLocation?) {
        self.expression = expression
        self.conditions = conditions
        self.next = next
        self._location = locationRef
    }

    /// Returns the first macro value assignment that is reachable from the receiver and whose conditions match the given set of parameter values, or nil if there is no such assignment value.  The returned assignment may be the receiver itself, or it may be any assignment that’s downstream in the linked list of macro value assignments, or it may be nil if there is none.  Unconditional macro value assignments are considered to match any conditions.  Conditions that reference parameters that don’t have a value in `paramValues` are only considered to match if the match pattern is `*`, i.e. the “match-anything” pattern (which is effectively a no-op).
    func firstMatchingCondition(_ paramValues: [MacroConditionParameter: [String]]) -> MacroValueAssignment? {
        // Starting with ourself, skip past any assignments that have one or more conditions that evaluate to false with respect to `conditions`.
        var value: MacroValueAssignment? = self
        while let v = value {
            // If there are no conditions at all, we have a match, so we can stop looking.
            guard let c = v.conditions else { break }
            // If we do have conditions we need to check if they all match; if so, we can also stop looking.
            if c.evaluate(paramValues) { break }
            // Otherwise skip this value and go on to the next one (if any).
            value = v.next
        }
        return value
    }

    /// Returns the first macro value assignment that is reachable from the receiver which has exactly the given `MacroConditionSet`.
    func firstMatchingConditionSet(_ set: MacroConditionSet?) -> MacroValueAssignment? {
        var value: MacroValueAssignment? = self
        while let v = value {
            if v.conditions == set { return v }
            value = v.next
        }
        return value
    }

    public var debugDescription: String {
        "\(conditions?.description ?? "")\'\(expression.stringRep)\'"
    }

    public var description: String {
        "MacroValueAssignment<\(debugDescription)>"
    }

    /// Dumps the list of assignments (condition sets and expressions) starting with the receiver.
    ///
    /// - remark: The receiver doesn't know its macro declaration or type.  Only the table it's part of knows that.
    public func dump() -> String {
        var value = self
        var result = "\(value.debugDescription)"
        while let next = value.next {
            value = next
            result += " -> \(value.debugDescription)"
        }
        return result
    }

    // MARK: Serialization

    public func serialize<T: Serializer>(to serializer: T) {
        serializer.beginAggregate(4)
        serializer.serialize(expression)
        serializer.serialize(conditions)
        serializer.serialize(next)
        serializer.serialize(_location)
        serializer.endAggregate()
    }

    public init(from deserializer: any Deserializer) throws {
        try deserializer.beginAggregate(4)
        self.expression = try deserializer.deserialize()
        self.conditions = try deserializer.deserialize()
        self.next = try deserializer.deserialize()
        self._location = try deserializer.deserialize()
    }
}

public struct MacroValueAssignmentLocation: Sendable, Equatable {
    public let path: Path
    public let startLine: Int
    public let endLine: Int
    public let startColumn: Int
    public let endColumn: Int

    @_spi(Testing) public init(path: Path, startLine: Int, endLine: Int, startColumn: Int, endColumn: Int) {
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.startColumn = startColumn
        self.endColumn = endColumn
    }
}

/// Most assignments (spec defaults, PIF settings, overrides) have no location, so the location is stored behind a reference to keep `MacroValueAssignment` small.
/// Nodes copied when tables are merged share the same instance.
/// Line numbers and columns are clamped to UInt32. Values that large cannot occur in practice, and exceeding the range degrades silently and gracefully.
package final class InternedMacroValueAssignmentLocation: Serializable, Sendable {
    private let _pathRef: UInt32
    private let _startLine: UInt32
    private let _endLine: UInt32
    private let _startColumn: UInt32
    private let _endColumn: UInt32

    var pathRef: OrderedSet<Path>.Index { Int(_pathRef) }
    public var startLine: Int { Int(_startLine) }
    public var endLine: Int { Int(_endLine) }
    var startColumn: Int { Int(_startColumn) }
    var endColumn: Int { Int(_endColumn) }

    private static func clamp(_ value: Int) -> UInt32 {
        return UInt32(clamping: value)
    }

    /// Only corrupted data would be outside of the clamp-range.
    private static func checked(_ value: Int) throws -> UInt32 {
        guard let narrowed = UInt32(exactly: value) else {
            throw DeserializerError.unexpectedValue("macro assignment location value \(value) does not fit in a UInt32")
        }
        return narrowed
    }

    package init(pathRef: OrderedSet<Path>.Index, startLine: Int, endLine: Int, startColumn: Int, endColumn: Int) {
        self._pathRef = Self.clamp(pathRef)
        self._startLine = Self.clamp(startLine)
        self._endLine = Self.clamp(endLine)
        self._startColumn = Self.clamp(startColumn)
        self._endColumn = Self.clamp(endColumn)
    }

    public func serialize<T>(to serializer: T) where T : SWBUtil.Serializer {
        serializer.beginAggregate(5)
        serializer.serialize(pathRef)
        serializer.serialize(startLine)
        serializer.serialize(endLine)
        serializer.serialize(startColumn)
        serializer.serialize(endColumn)
        serializer.endAggregate()
    }

    public init(from deserializer: any SWBUtil.Deserializer) throws {
        try deserializer.beginAggregate(5)
        self._pathRef = try Self.checked(try deserializer.deserialize())
        self._startLine = try Self.checked(try deserializer.deserialize())
        self._endLine = try Self.checked(try deserializer.deserialize())
        self._startColumn = try Self.checked(try deserializer.deserialize())
        self._endColumn = try Self.checked(try deserializer.deserialize())
    }
}



@inline(__always)
private func insertCopiesOfMacroValueAssignmentNodes(_ srcAsgn: MacroValueAssignment, inFrontOf dstAsgn: MacroValueAssignment?, keepingShadowedAssignments: Bool = false) -> MacroValueAssignment {
    struct PendingMacroValueAssignment {
        let expression: MacroExpression
        let conditions: MacroConditionSet?
        let locationRef: InternedMacroValueAssignmentLocation?
    }

    // If we aren't inserting in front of anything, we can preserve the input as is.
    //
    // This is a very important optimization as it ensures that inserting a pre-bound table into an otherwise empty table will avoid duplicating assignments.
    if dstAsgn == nil {
        return srcAsgn
    }

    // If the source list contains a literal, we know evaluation will never look past it -- thus we can bypass the append entirely and share the node.
    if !keepingShadowedAssignments && srcAsgn.containsUnconditionalLiteralInChain {
        return srcAsgn
    }

    var currentAssignment: MacroValueAssignment? = srcAsgn
    var newAssignments: [PendingMacroValueAssignment] = []
    // First traverse srcAsgn, adding to the list
    while let current = currentAssignment {
        newAssignments.append(PendingMacroValueAssignment(expression: current.expression, conditions: current.conditions, locationRef: current._location))
        currentAssignment = current.next
    }

    var newCurrent: MacroValueAssignment? = dstAsgn
    for i in newAssignments.indices.reversed() {
        let assignment = MacroValueAssignment(expression: newAssignments[i].expression, conditions: newAssignments[i].conditions, next: newCurrent, locationRef: newAssignments[i].locationRef)
        newCurrent = assignment
    }
    return newCurrent!
}

private extension MacroValueAssignment {
    /// Returns true if unconditional assignment in the list is a literal.
    var containsUnconditionalLiteralInChain: Bool {
        var currentAssignment: MacroValueAssignment? = self
        while let current = currentAssignment {
            if current.expression.isLiteral && current.conditions == nil {
                return true
            }
            currentAssignment = current.next
        }
        return false
    }
}
