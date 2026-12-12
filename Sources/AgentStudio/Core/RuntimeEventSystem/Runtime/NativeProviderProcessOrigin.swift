import Foundation

/// The first native provider above an authenticated hook, independent of terminal ancestry.
package struct NativeProviderProcessOrigin: Equatable, Sendable {
    package let process: ZmxProcessIncarnation
    package let endpoint: String?

    package init(process: ZmxProcessIncarnation, endpoint: String?) {
        self.process = process
        self.endpoint = endpoint
    }

    package func isCurrent() -> Bool {
        DarwinProcessChainFactsReader().bsdInfo(of: process.pid)?.incarnation == process
    }
}
