import AgentStudioProgrammaticControl

/// Selects compiled recipes at the CLI boundary; the index is the real production default.
package struct IPCCompiledInvocationResolver: Sendable {
    private let index: IPCBuiltInMethodIndex

    package init(index: IPCBuiltInMethodIndex = IPCBuiltInMethodIndex()) {
        self.index = index
    }

    package func resolve(
        arguments: [String], authenticationMethod: String?, inputs: IPCBuiltInMethodCatalogInputs
    ) throws -> [IPCAnyMethodDescriptor] {
        let arguments = IPCControlCLIVerb.canonicalArguments(arguments)
        if arguments.first == "command.execute" {
            let authentication =
                try authenticationMethod.map {
                    try resolve(arguments: [$0], authenticationMethod: nil, inputs: inputs)
                } ?? []
            let execution = try IPCAnyMethodDescriptor(erasing: IPCCommandMethodComposition.compiledExecute())
            return authentication + [execution]
        }
        let selected = try selectedEntry(arguments: arguments)
        var requiredEntries = [selected]
        if let name = arguments.first, PaneCLIVerb(rawValue: name)?.ordered == true {
            guard let claim = index.entry(named: "pane.writer.claimEpoch") else {
                throw IPCMethodDescriptorRepresentationLookupError.missingMethod("pane.writer.claimEpoch")
            }
            requiredEntries.insert(claim, at: 0)
        }
        if let authenticationMethod, selected.name != IPCAuthLoginMethodSyntax.methodName,
            selected.name != IPCClientSessionAuthentication.claimMethodName
        {
            guard let authentication = index.entry(named: authenticationMethod) else {
                throw IPCMethodDescriptorRepresentationLookupError.missingMethod(authenticationMethod)
            }
            requiredEntries.insert(authentication, at: 0)
        }
        return try requiredEntries.map { try $0.makeRepresentation(inputs: inputs).erasedDescriptor }
    }

    package func resolve(
        arguments: [String], authenticated: Bool, inputs: IPCBuiltInMethodCatalogInputs
    ) throws -> [IPCAnyMethodDescriptor] {
        try resolve(
            arguments: arguments, authenticationMethod: authenticated ? IPCAuthLoginMethodSyntax.methodName : nil,
            inputs: inputs)
    }

    package func localHelp(
        arguments: [String], inputs: IPCBuiltInMethodCatalogInputs? = nil
    ) throws -> String? {
        try IPCDescriptorCLIHelp.localHelp(arguments: arguments, index: index, inputs: inputs)
    }

    private func selectedEntry(arguments: [String]) throws -> IPCBuiltInMethodIndexEntry {
        guard let name = arguments.first else {
            throw IPCDescriptorInvocationError.unknownMethod(named: "", index: index)
        }
        if let verb = PaneCLIVerb(rawValue: name), let entry = index.entry(named: verb.methodName(arguments: arguments))
        {
            return entry
        }
        if let exact = index.entry(named: name) { return exact }
        let candidates = index.entries.flatMap { entry in
            entry.modelCalls.compactMap { projection -> (IPCBuiltInMethodIndexEntry, Int)? in
                let prefix = projection.variant.rawValue.split(separator: " ").map(String.init)
                return arguments.starts(with: prefix) ? (entry, prefix.count) : nil
            }
        }
        guard let longest = candidates.map({ $0.1 }).max() else {
            throw IPCDescriptorInvocationError.unknownMethod(named: name, index: index)
        }
        let matches = candidates.filter { $0.1 == longest }
        guard matches.count == 1, let candidate = matches.first else {
            throw IPCDescriptorInvocationError(
                reason: .ambiguousInvocation, fieldPath: "$", expected: "one descriptor model projection")
        }
        return candidate.0
    }

}
