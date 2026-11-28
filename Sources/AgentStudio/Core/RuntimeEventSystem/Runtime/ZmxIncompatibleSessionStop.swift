import AgentStudioInfrastructure
import Darwin
import Foundation

/// Protocol-independent retirement, called only by explicit restart or admitted final-owner cleanup.
package enum ZmxIncompatibleSessionStop {
    struct ProcessEvidence {
        let incarnation: ZmxProcessIncarnation
        let parentPID: Int32
        let groupPID: Int32
    }

    package struct VerifiedSession: Equatable, Sendable {
        package let daemon: ZmxProcessIncarnation
        package let terminalLeader: ZmxProcessIncarnation
    }

    @concurrent nonisolated package static func stop(
        sessionID: ZmxSessionID, directory: String, expectedIdentity: Data?
    ) async throws {
        try await stop(
            sessionID: sessionID, directory: directory, expectedIdentity: expectedIdentity, reviewedDaemon: nil)
    }

    @concurrent nonisolated package static func stop(
        sessionID: ZmxSessionID, directory: String, expectedIdentity: Data?, expectedDaemon: ZmxProcessIncarnation
    ) async throws {
        try await stop(
            sessionID: sessionID, directory: directory, expectedIdentity: expectedIdentity,
            reviewedDaemon: expectedDaemon)
    }

    @concurrent nonisolated private static func stop(
        sessionID: ZmxSessionID, directory: String, expectedIdentity: Data?, reviewedDaemon: ZmxProcessIncarnation?
    ) async throws {
        let expected = try expectedIdentity.map(ZmxSessionIdentity.decode)
        let bootID = expected == nil ? nil : try await WorkspaceUndoJournalClock.current().bootID
        if let reviewedDaemon, let expected, reviewedDaemon != expected.daemon || bootID != expected.bootID {
            throw ZmxSessionControlFailure.identityMismatch
        }
        if reviewedDaemon == nil, let expected, let bootID,
            try ZmxSessionControl.originalFamilyIsExtinct(expected: expected, bootID: bootID)
        {
            return
        }
        let path = try socketPath(sessionID: sessionID, directory: directory)
        if expected == nil, reviewedDaemon == nil {
            if try ZmxSessionControl.endpointIsAbsent(path: path) || endpointIsDead(path: path) { return }
        }
        let daemon = try verifiedDaemon(path: path, matching: reviewedDaemon ?? expected?.daemon)
        let queue = kqueue()
        guard queue >= 0 else { throw ZmxSessionControlFailure.processUnverifiable }
        defer { close(queue) }
        var change = kevent(
            ident: UInt(daemon.pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
            throw signalFailure(errno: errno, reviewedDaemon: reviewedDaemon)
        }
        // Registration precedes the final identity check and the signal: an immediate exit cannot be lost.
        _ = try verifiedDaemon(path: path, matching: daemon)
        try Task.checkCancellation()
        guard Darwin.kill(daemon.pid, SIGTERM) == 0 else {
            throw signalFailure(errno: errno, reviewedDaemon: reviewedDaemon)
        }
        let deadline = ContinuousClock.now.advanced(by: AppPolicies.WorkspacePersistence.sessionControlTimeout)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw ZmxSessionControlFailure.awaitingProcessExit }
            let components = remaining.components
            var timeout = timespec(
                tv_sec: Int(components.seconds), tv_nsec: Int(components.attoseconds / 1_000_000_000))
            var event = kevent()
            let count = kevent(queue, nil, 0, &event, 1, &timeout)
            if count < 0, errno == EINTR { continue }
            guard count == 1, event.flags & UInt16(EV_ERROR) == 0,
                event.ident == UInt(daemon.pid), event.fflags & UInt32(NOTE_EXIT) != 0
            else { throw ZmxSessionControlFailure.awaitingProcessExit }
            if let expected, let bootID,
                try !ZmxSessionControl.originalFamilyIsExtinct(expected: expected, bootID: bootID)
            {
                throw ZmxSessionControlFailure.awaitingProcessExit
            }
            return
        }
    }

    /// Preview an explicitly selected endpoint and obtain its unique PTY
    /// leader from the same process evidence used to verify the listener.
    @concurrent nonisolated package static func verifiedSession(
        sessionID: ZmxSessionID, directory: String
    ) async throws -> VerifiedSession {
        let path = try socketPath(sessionID: sessionID, directory: directory)
        guard try !ZmxSessionControl.endpointIsAbsent(path: path) else {
            throw ZmxSessionControlFailure.identityMismatch
        }
        let evidence = try listenerEvidence(processInspections: ownedProcesses()) {
            holdsSocket(pid: $0, path: path, kind: .listener)
        }
        return try selectVerifiedSession(processes: evidence.processes, holders: evidence.holders)
    }

    /// Validate the two already-reviewed PIDs before using a leader for capture.
    @concurrent nonisolated package static func currentTerminalLeaderPID(for reviewed: VerifiedSession) async -> Int32?
    {
        guard case .success(let leader) = processEvidence(forPID: reviewed.terminalLeader.pid),
            leader.incarnation == reviewed.terminalLeader, isTerminalLeader(leader, of: reviewed.daemon),
            ZmxSessionControl.currentIncarnation(forPID: reviewed.daemon.pid) == reviewed.daemon
        else { return nil }
        return leader.incarnation.pid
    }

    /// No connection or IPC request is made here. A creator retaining its listener makes the result ambiguous.
    package static func verifiedDaemon(path: String) throws -> ZmxProcessIncarnation {
        try verifyDaemon(processInspections: ownedProcesses()) { holdsSocket(pid: $0, path: path, kind: .listener) }
    }

    private static func verifiedDaemon(path: String, matching expected: ZmxProcessIncarnation?) throws
        -> ZmxProcessIncarnation
    {
        if let expected { try verifyReviewedEndpoint(path: path, daemon: expected) }
        let daemon: ZmxProcessIncarnation
        do {
            daemon = try verifiedDaemon(path: path)
        } catch {
            // If the daemon disappeared during endpoint verification, report a
            // proven stale target rather than an ambiguous inspection failure.
            if let expected { try verifyReviewedEndpoint(path: path, daemon: expected) }
            throw error
        }
        guard expected == nil || daemon == expected else { throw ZmxSessionControlFailure.identityMismatch }
        try verifyIncarnation(daemon)
        return daemon
    }

    private static func verifyReviewedEndpoint(path: String, daemon: ZmxProcessIncarnation) throws {
        guard try !ZmxSessionControl.endpointIsAbsent(path: path) else {
            throw ZmxSessionControlFailure.identityMismatch
        }
        try verifyIncarnation(daemon)
    }

    private static func verifyIncarnation(_ expected: ZmxProcessIncarnation) throws {
        switch processEvidence(forPID: expected.pid) {
        case .success(let evidence):
            guard evidence.incarnation == expected else { throw ZmxSessionControlFailure.identityMismatch }
        case .failure(let failure):
            guard failure.rawValue != ESRCH else { throw ZmxSessionControlFailure.identityMismatch }
            throw ZmxSessionControlFailure.processUnverifiable
        }
    }

    private static func signalFailure(errno: Int32, reviewedDaemon: ZmxProcessIncarnation?) -> ZmxSessionControlFailure
    {
        errno == ESRCH && reviewedDaemon != nil ? .identityMismatch : .processUnverifiable
    }

    /// A refused socket is dead only when no process still owns a bound endpoint, including creation's bind/listen gap.
    package static func endpointIsDead(path: String) throws -> Bool {
        var information = stat()
        guard lstat(path, &information) == 0 else {
            if errno == ENOENT { return false }
            throw ZmxSessionControlFailure.unavailable
        }
        return try endpointIsDead(
            isSocket: information.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
            connectionRefused: { try ZmxSessionControl.connectionIsRefused(path: path) },
            processInspections: { try ownedProcesses() },
            inspectBoundSocket: { holdsSocket(pid: $0, path: path, kind: .anyBound) })
    }

    static func endpointIsDead(
        isSocket: Bool, connectionRefused: () throws -> Bool,
        processInspections: () throws -> [Result<ProcessEvidence, POSIXErrorNumber>],
        inspectBoundSocket: (Int32) -> Result<Bool, POSIXErrorNumber>
    ) throws -> Bool {
        guard isSocket, try connectionRefused() else { return false }
        let processes = try verifiedProcesses(processInspections())
        return try socketHolders(processes: processes, inspectSocket: inspectBoundSocket).isEmpty
    }

    static func verifyDaemon(
        processInspections: [Result<ProcessEvidence, POSIXErrorNumber>],
        inspectListener: (Int32) -> Result<Bool, POSIXErrorNumber>
    ) throws -> ZmxProcessIncarnation {
        let evidence = try listenerEvidence(processInspections: processInspections, inspectListener: inspectListener)
        return try selectDaemon(processes: evidence.processes, holders: evidence.holders)
    }

    private static func listenerEvidence(
        processInspections: [Result<ProcessEvidence, POSIXErrorNumber>],
        inspectListener: (Int32) -> Result<Bool, POSIXErrorNumber>
    ) throws -> (processes: [ProcessEvidence], holders: [ProcessEvidence]) {
        let processes = try verifiedProcesses(processInspections)
        let holders = try socketHolders(processes: processes, inspectSocket: inspectListener)
        return (processes, holders)
    }

    private static func verifiedProcesses(
        _ processInspections: [Result<ProcessEvidence, POSIXErrorNumber>]
    ) throws -> [ProcessEvidence] {
        try processInspections.compactMap { result -> ProcessEvidence? in
            switch result {
            case .success(let evidence): return evidence
            case .failure(let failure):
                guard failure.rawValue == ESRCH else { throw ZmxSessionControlFailure.processUnverifiable }
                return nil
            }
        }
    }

    private static func socketHolders(
        processes: [ProcessEvidence], inspectSocket: (Int32) -> Result<Bool, POSIXErrorNumber>
    ) throws -> [ProcessEvidence] {
        try processes.filter { process in
            switch inspectSocket(process.incarnation.pid) {
            case .success(let holdsListener): return holdsListener
            case .failure(let failure):
                guard failure.rawValue == ESRCH else { throw ZmxSessionControlFailure.processUnverifiable }
                return false
            }
        }
    }

    static func selectDaemon(processes: [ProcessEvidence], holders: [ProcessEvidence]) throws -> ZmxProcessIncarnation {
        guard holders.count == 1, let daemon = holders.first,
            daemon.groupPID == daemon.incarnation.pid,
            processes.contains(where: { isTerminalLeader($0, of: daemon.incarnation) })
        else { throw ZmxSessionControlFailure.processUnverifiable }
        return daemon.incarnation
    }

    static func selectVerifiedSession(processes: [ProcessEvidence], holders: [ProcessEvidence]) throws
        -> VerifiedSession
    {
        let daemon = try selectDaemon(processes: processes, holders: holders)
        let leaders = processes.lazy.filter { isTerminalLeader($0, of: daemon) }.prefix(2)
        guard leaders.count == 1, let leader = leaders.first else { throw ZmxSessionControlFailure.processUnverifiable }
        return .init(daemon: daemon, terminalLeader: leader.incarnation)
    }

    private static func isTerminalLeader(_ terminal: ProcessEvidence, of daemon: ZmxProcessIncarnation) -> Bool {
        terminal.parentPID == daemon.pid && terminal.groupPID == terminal.incarnation.pid
    }

    private static func socketPath(sessionID: ZmxSessionID, directory: String) throws -> String {
        let name = sessionID.rawValue
        guard !name.contains("/"), !name.contains("\0"), name != ".", name != ".." else {
            throw ZmxSessionControlFailure.invalidSocketPath
        }
        return URL(fileURLWithPath: directory).appendingPathComponent(name).path
    }

    private static func ownedProcesses() throws -> [Result<ProcessEvidence, POSIXErrorNumber>] {
        let measured = proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), nil, 0)
        guard measured > 0 else { throw ZmxSessionControlFailure.processUnverifiable }
        var identifiers = [Int32](repeating: 0, count: Int(measured) / MemoryLayout<Int32>.stride + 4096)
        let capacity = identifiers.count * MemoryLayout<Int32>.stride
        let bytes = identifiers.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0, bytes < capacity else { throw ZmxSessionControlFailure.processUnverifiable }
        return identifiers.prefix(Int(bytes) / MemoryLayout<Int32>.stride).filter { $0 > 1 }.map(
            processEvidence(forPID:))
    }

    private static func processEvidence(forPID pid: Int32) -> Result<ProcessEvidence, POSIXErrorNumber> {
        guard pid > 1 else { return .failure(POSIXErrorNumber(EINVAL)) }
        var information = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &information, size) == size else {
            return .failure(POSIXErrorNumber(errno))
        }
        guard information.pbi_uid == geteuid(), information.pbi_pid == UInt32(pid) else {
            return .failure(POSIXErrorNumber(EACCES))
        }
        return .success(
            ProcessEvidence(
                incarnation: .init(
                    pid: pid, startSeconds: information.pbi_start_tvsec,
                    startMicroseconds: information.pbi_start_tvusec),
                parentPID: Int32(information.pbi_ppid), groupPID: Int32(information.pbi_pgid)))
    }

    private enum SocketHolderKind { case listener, anyBound }

    private static func holdsSocket(pid: Int32, path: String, kind: SocketHolderKind) -> Result<Bool, POSIXErrorNumber>
    {
        errno = 0
        let measured = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard measured > 0 else { return .failure(POSIXErrorNumber(errno)) }
        var descriptors = [proc_fdinfo](
            repeating: proc_fdinfo(), count: Int(measured) / MemoryLayout<proc_fdinfo>.stride + 32)
        let capacity = descriptors.count * MemoryLayout<proc_fdinfo>.stride
        errno = 0
        let bytes = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return .failure(POSIXErrorNumber(errno)) }
        guard bytes < capacity, Int(bytes).isMultiple(of: MemoryLayout<proc_fdinfo>.stride) else {
            return .failure(POSIXErrorNumber(EOVERFLOW))
        }
        for descriptor in descriptors.prefix(max(0, Int(bytes)) / MemoryLayout<proc_fdinfo>.stride)
        where descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
            var information = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            errno = 0
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &information, size) == size else {
                return .failure(POSIXErrorNumber(errno))
            }
            guard information.psi.soi_family == AF_UNIX, information.psi.soi_kind == SOCKINFO_UN else { continue }
            if kind == .listener, information.psi.soi_options & Int16(SO_ACCEPTCONN) == 0 { continue }
            var address = information.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path
            let boundPath = withUnsafeBytes(of: &address) {
                String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .utf8)
            }
            if boundPath == path { return .success(true) }
        }
        return .success(false)
    }
}
