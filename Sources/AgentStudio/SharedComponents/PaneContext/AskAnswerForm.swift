import AgentStudioInfrastructure
import SwiftUI

package struct AskAnswerForm: View {
    package struct DetailsAction {
        let control: PaneContextControlModel
        let scope: String
        let octiconLoader: OcticonLoader
        let isSelected: Bool
        let perform: @MainActor () -> Void

        package init(
            control: PaneContextControlModel, scope: String, octiconLoader: OcticonLoader,
            isSelected: Bool, perform: @escaping @MainActor () -> Void
        ) {
            self.control = control
            self.scope = scope
            self.octiconLoader = octiconLoader
            self.isSelected = isSelected
            self.perform = perform
        }
    }

    package enum Layout: Sendable, CaseIterable, Hashable { case messages, card }
    private let layout: Layout
    private let form: AskFormModel
    private let submitControl: PaneContextControlModel
    private let scope: String?
    private let choicePrompt: PaneContextControlModel?
    private let requiredField: PaneContextControlModel?
    private let details: DetailsAction?
    private let octiconLoader: OcticonLoader?
    private let onSubmit: @MainActor (AskFormDraft) -> Void
    @Binding private var draft: AskFormDraft
    package init(
        form: AskFormModel, draft: Binding<AskFormDraft>, submitControl: PaneContextControlModel,
        scope: String? = nil, layout: Layout = .card,
        choicePrompt: PaneContextControlModel? = nil, requiredField: PaneContextControlModel? = nil,
        details: DetailsAction? = nil, octiconLoader: OcticonLoader? = nil,
        onSubmit: @escaping @MainActor (AskFormDraft) -> Void
    ) {
        self.details = details
        self.choicePrompt = choicePrompt
        self.requiredField = requiredField
        self.form = form
        self._draft = draft
        self.layout = layout
        self.scope = scope
        self.submitControl = submitControl
        self.octiconLoader = octiconLoader
        self.onSubmit = onSubmit
    }
    package var body: some View {
        if layout == .card {
            Self.cardFormSurface(formContent)
        } else {
            Self.inlineFormSurface(formContent)
        }
    }

    package static func approvalReview<ScopeContent: View, LeadingAction: View>(
        _ form: AskFormModel.TimedApprovalReview,
        denialReason: Binding<String>, octiconLoader: OcticonLoader,
        onDecision: @escaping @MainActor (AskFormModel.TimedApprovalSelection) -> Void,
        @ViewBuilder grantScope: () -> ScopeContent,
        @ViewBuilder leadingAction: () -> LeadingAction
    ) -> some View {
        let scope = form.scope
        return inlineFormSurface(
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                compactInput(
                    placeholder: form.reason.label, text: denialReason,
                    identifier: form.reason.identifier(in: scope),
                    labelIdentifier: form.reason.identifier(in: scope) + ".label",
                    tooltip: form.reason.tooltip)
                grantScope()
                let navigation = leadingAction().fixedSize(horizontal: true, vertical: false)
                let decisions = approvalDecisionButtons(form, octiconLoader: octiconLoader, onDecision: onDecision)
                    .fixedSize(horizontal: true, vertical: false)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppStyles.General.Spacing.standard) {
                        navigation
                        Spacer(minLength: 0)
                        decisions
                    }
                    VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
                        navigation
                        decisions.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            })
    }

    private static func approvalDecisionButtons(
        _ form: AskFormModel.TimedApprovalReview, octiconLoader: OcticonLoader,
        onDecision: @escaping @MainActor (AskFormModel.TimedApprovalSelection) -> Void
    ) -> some View {
        HStack(spacing: AppStyles.General.Spacing.standard) {
            PaneContextActionButton(
                form.deny,
                role: .iconAlternative(iconTint: AppStyles.Shell.Sidebar.chipDangerColor, octiconLoader),
                scope: form.scope
            ) { onDecision(.deny) }
            PaneContextActionButton(
                form.approveOnce,
                role: .iconAlternative(iconTint: AppStyles.General.Accent.primaryColor, octiconLoader),
                scope: form.scope
            ) { onDecision(.approveOnce) }
            if form.windowChoices.count > 1 {
                PaneContextSplitCommitButton(
                    form.allowForWindow,
                    menuControl: form.durationMenu,
                    scope: form.scope,
                    octiconLoader: octiconLoader,
                    choices: form.windowChoices.map {
                        .init(id: $0.durationSeconds, label: $0.label, isSelected: $0.isSelected)
                    },
                    onPrimary: { onDecision(.allowForWindow(durationSeconds: form.selectedDurationSeconds)) },
                    onSelectChoice: { onDecision(.allowForWindow(durationSeconds: $0)) })
            } else {
                PaneContextActionButton(form.allowForWindow, role: .iconCommit(octiconLoader), scope: form.scope) {
                    onDecision(.allowForWindow(durationSeconds: form.selectedDurationSeconds))
                }
            }
        }
    }

    package static func approvalReview<ScopeContent: View>(
        _ form: AskFormModel.TimedApprovalReview,
        denialReason: Binding<String>, octiconLoader: OcticonLoader,
        onDecision: @escaping @MainActor (AskFormModel.TimedApprovalSelection) -> Void,
        @ViewBuilder grantScope: () -> ScopeContent
    ) -> some View {
        approvalReview(
            form, denialReason: denialReason, octiconLoader: octiconLoader,
            onDecision: onDecision, grantScope: grantScope
        ) { EmptyView() }
    }

    /// Single-line recessed dark input that grows to four lines; shared across both `Messages` and `Approvals`.
    @ViewBuilder
    private static func compactInput(
        placeholder: String, text: Binding<String>, identifier: String, labelIdentifier: String,
        tooltip: ControlTooltipRenderValue? = nil
    ) -> some View {
        let field = TextField(placeholder, text: text, axis: .vertical)
            .accessibilityLabel(placeholder)
            .accessibilityIdentifier(identifier)
            .lineLimit(1...4)
            .textFieldStyle(.plain)
            .padding(.horizontal, AppStyles.General.Spacing.loose)
            .padding(.vertical, AppStyles.Components.PaneContext.compactInputVerticalPadding)
            .background {
                RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                    .fill(Color.black.opacity(AppStyles.Components.PaneContext.compactInputFillOpacity))
                    .overlay {
                        RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                            .stroke(Color.white.opacity(AppStyles.General.Stroke.muted))
                    }
                AccessibilityLabelBridge(identifier: labelIdentifier, label: placeholder, role: .staticText)
            }
        if let tooltip {
            field.controlHelp(tooltip)
        } else {
            field
        }
    }

    /// Flat container for forms already hosted inside `PaneContextRowSurface` (no double-nested card).
    private static func inlineFormSurface(_ content: some View) -> some View {
        content
            .font(.system(size: AppStyles.General.Typography.textSm))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func cardFormSurface(_ content: some View) -> some View {
        content
            .font(.system(size: AppStyles.General.Typography.textSm))
            .padding(AppStyles.Components.PopoverPanel.contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: AppStyles.General.CornerRadius.panel)
                    .fill(Color.primary.opacity(AppStyles.General.Fill.subtle))
            }
    }

    private var formContent: some View {
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.standard) {
            switch form {
            case .approval(_, _, let reason):
                approvalReason(reason)
            case .choice(let options, let presentation):
                choices(options, presentation: presentation)
            case .freeText(let placeholder):
                let label = placeholder ?? "Reply"
                if layout == .messages {
                    Self.compactInput(
                        placeholder: label, text: $draft.text, identifier: fieldIdentifier("text"),
                        labelIdentifier: fieldIdentifier("text-label"))
                } else {
                    TextField(label, text: $draft.text, axis: .vertical)
                        .accessibilityLabel(label)
                        .accessibilityIdentifier(fieldIdentifier("text"))
                }
            case .elicitation(let properties):
                ForEach(properties.indices, id: \.self) { index in propertyControl(properties[index]) }
            }
            commitRow
        }
    }

    @ViewBuilder private func approvalReason(_ reason: PaneContextControlModel) -> some View {
        switch layout {
        case .card:
            TextField(reason.label, text: $draft.text)
                .accessibilityLabel(reason.label)
                .accessibilityIdentifier(fieldIdentifier("reason"))
                .controlHelp(reason.tooltip)
        case .messages:
            Self.compactInput(
                placeholder: reason.label, text: $draft.text, identifier: fieldIdentifier("reason"),
                labelIdentifier: fieldIdentifier("reason-label"), tooltip: reason.tooltip)
        }
    }

    @ViewBuilder private func choices(_ options: [AskChoiceModel], presentation: AskChoicePresentation) -> some View {
        if presentation == .checkboxes {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                ForEach(options.indices, id: \.self) { index in checkbox(options[index]) }
            }
        } else if presentation == .picker {
            Picker(choicePrompt?.label ?? "", selection: singleChoiceBinding) {
                Text(choicePrompt?.label ?? "").tag(String?.none)
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].label).tag(String?.some(options[index].id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel(choicePrompt?.label ?? "")
            .accessibilityIdentifier(fieldIdentifier("choice"))
        } else {
            VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
                ForEach(options.indices, id: \.self) { index in radioOption(options[index]) }
            }
            .accessibilityIdentifier(fieldIdentifier("choice"))
        }
    }

    private var singleChoiceBinding: Binding<String?> {
        Binding(
            get: { draft.selectedChoices.first },
            set: { selected in
                if let selected { draft.setChoice(selected, selected: true, allowsMultiple: false) }
            })
    }

    private var canSubmit: Bool {
        switch form {
        case .choice(_, .radio), .choice(_, .picker): !draft.selectedChoices.isEmpty
        case .elicitation(let properties):
            properties.allSatisfy { property in
                guard property.required else { return true }
                if case .boolean = property.kind { return true }
                return !(draft.fields[property.name] ?? "").isEmpty
            }
        // The existing multiple-choice contract admits an empty list; keep that schema.
        case .choice(_, .checkboxes), .approval, .freeText: true
        }
    }

    private func radioOption(_ option: AskChoiceModel) -> some View {
        let isSelected = draft.selectedChoices.contains(option.id)
        return AskOptionRow(
            label: option.label, isSelected: isSelected, allowsMultiple: false,
            action: { draft.setChoice(option.id, selected: true, allowsMultiple: false) }
        )
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: option.control.identifier(in: scope), label: option.control.label,
                value: isSelected ? "Selected" : "Not selected",
                role: .radioButton, isSelected: isSelected,
                help: option.control.tooltip.text,
                action: { draft.setChoice(option.id, selected: true, allowsMultiple: false) })
        }
    }

    private func checkbox(_ option: AskChoiceModel) -> some View {
        let isSelected = draft.selectedChoices.contains(option.id)
        return AskOptionRow(
            label: option.label, isSelected: isSelected, allowsMultiple: true,
            action: { draft.setChoice(option.id, selected: !isSelected, allowsMultiple: true) }
        )
        .accessibilityHidden(true)
        .background {
            AccessibilityPressBridge(
                identifier: option.control.identifier(in: scope), label: option.control.label,
                value: isSelected ? "Selected" : "Not selected",
                role: .checkBox, isSelected: isSelected,
                help: option.control.tooltip.text,
                action: { draft.setChoice(option.id, selected: !isSelected, allowsMultiple: true) })
        }
    }

    private var commitRow: some View {
        HStack(spacing: AppStyles.General.Spacing.standard) {
            if let details {
                PaneContextActionButton(
                    details.control, role: .details(details.octiconLoader), scope: details.scope,
                    isSelected: details.isSelected, action: details.perform)
            }
            Spacer(minLength: 0)
            if case .approval(let approve, let deny, _) = form {
                if let octiconLoader {
                    PaneContextActionButton(
                        deny,
                        role: .iconAlternative(iconTint: AppStyles.Shell.Sidebar.chipDangerColor, octiconLoader),
                        scope: scope
                    ) { submitDecision(.deny) }
                    PaneContextActionButton(approve, role: .iconCommit(octiconLoader), scope: scope) {
                        submitDecision(.approve)
                    }
                } else {
                    PaneContextActionButton(deny, role: .alternative, scope: scope) { submitDecision(.deny) }
                    PaneContextActionButton(approve, role: .commit, scope: scope) { submitDecision(.approve) }
                }
            } else {
                PaneContextActionButton(submitControl, role: .commit, scope: scope) { onSubmit(draft) }
                    .disabled(!canSubmit)
            }
        }
    }

    private func submitDecision(_ decision: ApprovalDecisionModel) {
        var answer = draft
        answer.approvalDecision = decision
        onSubmit(answer)
    }

    @ViewBuilder
    private func propertyControl(_ property: ElicitationPropertyModel) -> some View {
        let title = property.title
        VStack(alignment: .leading, spacing: AppStyles.General.Spacing.tight) {
            if case .boolean = property.kind {
                EmptyView()
            } else {
                HStack(spacing: AppStyles.General.Spacing.tight) {
                    Text(title).fontWeight(.medium)
                    if property.required, let requiredField {
                        Text("*").accessibilityLabel(requiredField.label).foregroundStyle(.secondary)
                    }
                }
            }
            switch property.kind {
            case .boolean:
                Toggle(
                    title,
                    isOn: Binding(
                        get: { draft.booleans[property.name] ?? false },
                        set: { draft.booleans[property.name] = $0 })
                )
                .toggleStyle(.checkbox)
                .accessibilityHidden(true)
                .background {
                    AccessibilityPressBridge(
                        identifier: fieldIdentifier(property.name), label: title,
                        value: String(draft.booleans[property.name] ?? false), help: property.description,
                        action: { draft.booleans[property.name] = !(draft.booleans[property.name] ?? false) })
                }
            case .string(let choices?, _, _, _):
                Picker(title, selection: fieldBinding(property.name)) {
                    Text(choicePrompt?.label ?? "").tag("")
                    ForEach(choices, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityIdentifier(fieldIdentifier(property.name))
            case .string, .number, .integer:
                TextField(title, text: fieldBinding(property.name))
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(fieldIdentifier(property.name))
                    .onSubmit { onSubmit(draft) }
            }
            if let description = property.description { Text(description).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func fieldBinding(_ name: String) -> Binding<String> {
        Binding(get: { draft.fields[name] ?? "" }, set: { draft.fields[name] = $0 })
    }

    private func fieldIdentifier(_ name: String) -> String {
        "pane-context.field.\(scope.map { $0 + "." } ?? "")\(name)"
    }
}

/// Recessed dark option row for single-choice (radio) and multi-choice (checkbox) asks.
private struct AskOptionRow: View {
    let label: String
    let isSelected: Bool
    let allowsMultiple: Bool
    let action: @MainActor () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: AppStyles.General.Spacing.loose) {
                indicator
                Text(label)
                    .font(.system(size: AppStyles.General.Typography.textSm))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, AppStyles.General.Spacing.loose)
            .padding(.vertical, AppStyles.Components.PaneContext.compactInputVerticalPadding)
            .background {
                RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                    .fill(rowFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppStyles.Components.PaneContext.formControlCornerRadius)
                            .stroke(rowBorder)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder private var indicator: some View {
        if allowsMultiple {
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(isSelected ? AppStyles.General.Accent.committingControlFill : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(
                                isSelected
                                    ? AppStyles.General.Accent.committingControlFill
                                    : Color.white.opacity(0.35),
                                lineWidth: 1.5)
                    }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AppStyles.General.Accent.committingControlForeground)
                }
            }
            .frame(width: 13, height: 13)
            .accessibilityHidden(true)
        } else {
            ZStack {
                Circle()
                    .stroke(
                        isSelected
                            ? AppStyles.General.Accent.primaryColor
                            : Color.white.opacity(0.35),
                        lineWidth: 1.5)
                if isSelected {
                    Circle()
                        .fill(AppStyles.General.Accent.primaryColor)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 13, height: 13)
            .accessibilityHidden(true)
        }
    }

    private var rowFill: Color {
        if isSelected { return AppStyles.General.Accent.primaryColor.opacity(AppStyles.General.Fill.selected) }
        if isHovered { return Color.white.opacity(AppStyles.General.Fill.hover) }
        return Color.black.opacity(AppStyles.Components.PaneContext.compactInputFillOpacity)
    }

    private var rowBorder: Color {
        isSelected
            ? AppStyles.General.Accent.primaryColor.opacity(0.65)
            : Color.white.opacity(AppStyles.General.Stroke.muted)
    }
}
