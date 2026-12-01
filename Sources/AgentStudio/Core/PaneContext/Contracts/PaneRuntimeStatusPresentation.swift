/// A launch identity and terminal lifecycle status prepared for both pane status surfaces.
package struct PaneRuntimeStatusPresentation: Sendable, Equatable {
    package let title: String?
    package let line: StatusLine?

    package init(title: String?, line: StatusLine?) {
        self.title = title
        self.line = line
    }
}
