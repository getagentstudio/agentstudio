# Implementation plan

One PR, `fix/message-lifecycle-recovery`, base 05bb1bec4, unmerged. Design rules D1–D6 and checks V1–V7 in ../design.md are the oracle.

1. Lifecycle: D1/D2, V1/V2. Sessions reducer, pane-context startup reconciliation, permanent regression tests.
2. Message paint: D3/D5, V3/V5. Shared compact outcome badge, exhaustive typed projection and native tests; preserve age width and feedback failure.
3. Approvals: D6, V6. Typed duration from settlement, shared badge, responsive layout and native geometry/decision tests. Do not alter authorization.
4. History: D4, V4. Existing count fold/retention, independent filter and person action, hide transaction and permanent tests. Sequence after shared Messages paint edits.
5. Integrate, format/lint, focused gates, commit then full `mise run test` on clean HEAD; J1/J9/J15 debug baseline/candidate evidence, gallery, independent read-only review, PR and required CI. Leave candidate running; owner retains merge/release authority.
