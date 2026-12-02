# Interactive Keymap Overlay — implementation plan

Status: IMPLEMENTED_SOURCE / VERIFICATION_PENDING
Baseline: `0ba92ed7acda1ee1eb35a4ecd734e23180a18c11`
Scope: D4 mapping policy and D5 product surface. One feature PR; no release or installation in this PR.

## Product contract

- Invoke the existing inspect-current-keymap action (default TV long press). Show a centered panel occupying approximately 80% of the current display's usable width and height, not macOS native full screen. Preserve translucent native material and adaptive light/dark contrast.
- All 13 physical buttons and their mapping cards are individually selectable. Default overview retains a central physical remote and legible left/right cards. Selected button opens an inline editor within the same panel; preserve geometry and allow switching buttons without leaving the panel.
- Single, double and long press are individually visible, including disabled/unconfigured states. Provide applicable preset action search/category selection, custom shortcut recording/clear, enable/disable, permitted trigger/repeat behaviors, reset, cancel and save inside the same panel. No Settings navigation, sheets or secondary editor windows from the overlay. Inline validation and confirmation are permitted.
- The microphone button is selectable for explanation only; SHORT remains no-op and LONG remains direct RC003 remote voice. Voice receiver configuration and retired voice modes are out of scope.
- Save applies immediately to the shared configuration; remain open and refresh the overview. Cancel discards only the draft. Close by explicit close, Escape or another deliberate inspect gesture; a release alone never closes the panel. An unsaved draft must not be silently discarded by switching targets or closing (inline save/discard/cancel).
- The existing settings surface remains available and shares edit policy, not a second preference store.

## Source audit

| Evidence (at baseline) | Consequence |
| --- | --- |
| KeyMapping/KeymapOverlay.swift: KeymapOverlayLayout, panelSize 600x550, mapSize 600x500, fixed coordinates, 142pt cards, 8.9pt action font; position uses visible.maxY minus height and 34. | Rework layout, not scale a screenshot; calculate panel from visibleFrame, center and constrain. |
| KeymapPresentation.resolve uses preferredApplicationRoute and resolved binding/profile; presentation is passed by value into NSHostingView. | Retain resolved route at open and observe store changes; refresh using frozen route, not current panel focus. |
| KeymapOverlayController uses borderless nonactivating NSPanel, statusBar level, orderFrontRegardless. | Explicit key-window/focus behavior for search and recording; restore prior focus safely on close; no forced activation of unrelated apps. |
| main.swift around 4455, 6189–6213, 6236–6249, 6284–6287, 6348, 6394, 6566–6571, 6612–6656, 6920: contextualOverlayButton, auto-dismiss work item, HID disconnect, release, new press, repeat action and shutdown. | Replace transient ownership consistently across all sites, not just the window view. Preserve reconnect-held state and normal press/end/cancel paths. |
| SettingsView.swift 138–183, 1239–1243, 1845+, 2192–2362: sheet-based recorder, private scope/category and gesture normalization. | Extract reusable edit policy, selector and recorder body. Settings may wrap shared body in existing sheet; overlay embeds it inline. |
| MappingStore.swift 104–129, 180–250, 299–318, 538–612, 741–776: global and app template storage, per-slot global pinning, save-on-mutation. | Single canonical store, explicit scope and target UUID. No implicit global fallback for missing/deleted template. |
| SettingsView.swift 1747–1766 reset: a globally pinned single binding falls through to global reset. | New editor must reset only writable slots in explicitly chosen scope; avoid copying cross-scope reset behavior. |
| MappingStore.swift 1080–1120: performSaveBatch, atomic JSON write, UserDefaults mirror; save catches/logs errors. | Add narrowly scoped, result-bearing transaction for a button edit; do not claim disk persistence from a setter. |
| ShortcutCaptureMonitor.swift: neutral-wait, owned-gesture state, onStopped, cancellation drain; SettingsView.swift 2899–3080 wraps this in ShortcutRecorderSheet. | Reuse state machine, retain capture until release drain, do not replace with ad-hoc keyDown or introduce competing monitors. |
| AGENTS.md and KeymapOverlayTests.swift | Preserve microphone invariant and 300ms threshold, existing app/gesture behavior; machine installation outside CI. |
| .github/workflows/remoteorbit-ci.yml | V2 reusable CI; Draft skips governed product tests. AGENTS.md's older runner-label statement is stale relative to executable workflow; do not change runner authorization in this feature. |

## Architecture decision

Options: (A) enlarge preview and navigate to Settings (rejected: product contract); (B) copy Settings behavior to overlay with independent writes (rejected: divergent policy and persistence); (C) shared mapping editor policy plus shared inline recorder and host-specific UI, existing store authority (selected). No new config schema, provider, driver or background process.

State ownership:
- MappingStore owns committed configuration and persistence. Use scoped button edit snapshot/draft as transient UI state, not a persisted shadow store.
- On open, capture target application route before any panel focus change, resolve and freeze active template UUID. Keep the app identity and scope visible. If no active template exists, explicitly display global effective scope; never create a template or silently redirect a stale template edit. Existing template management stays in Settings.
- Model writable slots individually. Global pins display their effective global source; an app edit cannot modify them. Explicit global scope changes only global configuration. A draft is tied to button + scope + template identity. Revalidate target, pin state and original relevant values at save; if changed elsewhere, show reload/conflict instead of silently overwriting. Do not store merged effective profiles back into unrelated template slots.
- Reuse existing action catalog restrictions and repeat/advanced-gesture compatibility; no unrestricted voice-only actions. Reset uses correct global/template preset for writable slots only.
- Proposed save transaction: validate complete draft and target, stage configuration in memory, encode and atomically write canonical file, then publish committed state and update legacy mirror. Reuse existing persistence helpers or minimally refactor them; no partial write on failed transaction. Preserve existing schema and unrelated mappings. Test success, failure and stale target. Do not change broad persistence behavior unnecessarily.
- A keyboard-capture owner is unique across both hosts; either reject a second capture or terminate/drain the first before starting another. Capture requests are bound to original button, slot and session identity; late callbacks cannot update a different draft. Esc cancels recording first; outside recording it exits editor/panel via dirty-state policy. Permission failure remains inline and recoverable. Search and ordinary keyboard input must not be captured unless recording.
- Overlay lifecycle: closed -> overview -> editing -> recording (with draining transition) -> editing/overview -> closed. Distinct physical inspect gesture opens/toggles once; duplicate/repeat events in a held press do not toggle. Release re-arms invocation without closing. Remove obsolete timer and disconnect/release dismissal coupling; on HID disconnect preserve usable mouse/keyboard panel and normal HID cleanup, on shutdown cancel/drain safely. Do not strand held injected keys or reroute existing press leases. Review focus behavior during real voice capture; never interrupt or change voice ownership from this feature.

## Implementation work packages (same PR)

### WP01 — adaptive panel and lifecycle
Refactor KeymapOverlay.swift/controller and only the contextual-action seam of main.swift. Geometry from chosen screen visibleFrame; minimum readable font sizes, responsive rows, scrolling on limited heights, no overlapping/truncated cards, selected state, dark/light, accessible buttons and labels. Prefer system materials; no forced window resize when editing. Preserve 13-button spatial identity and clickable directional/volume subdivisions. Keep existing read model tests or update expectations intentionally for disabled slots.

### WP02 — shared inline edit workflow
Extract scope-aware mapping edit policy and preset filtering from SettingsView.swift, with shared reusable action selection and recorder content using ShortcutCaptureMonitor. Add inline editing with search, selection, per-slot scope/status, enable, repeat, record/clear, reset, save/cancel. Introduce only necessary scoped draft/transaction support in MappingStore. Reuse published updates and avoid focus-dependent route changes. No duplicate action definitions or preference schemas. Preserve Settings navigation and voice-specific screens.

### WP03 — concentrated validation and integration
Add tests for geometry, session lifecycle, repeated invocation, release/disconnect, frozen route, app/global slot isolation, missing or changed template, draft cancellation, reset scope, save atomicity/error, recorder ownership/drain/late callback and action category parity. Keep existing KeymapOverlayTests, SettingsMappingNavigationTests, MappingStoreRoutingTests, ShortcutCaptureMonitorTests, ButtonGestureRecognizerTests, ButtonActionTests, HIDButtonDownPolicyTests, RemoteVoiceKeyMappingTests and applicable voice product contracts. Prefer behavioral tests over string-only source tests.
Update docs/DOMAIN_MAP.md and README product entry as appropriate. Check CI catalog for new Swift files/tests (settings-focused and shortcuts-focused routes); extend only affected paths/test IDs when necessary. main.swift is shared by broad existing lanes; do not weaken routes or expand unrelated coverage. No new runner or workflow.

## Acceptance matrix

| Case | Expected |
| --- | --- |
| Open from Chrome/Codex/unknown app, move focus to overlay/search | Same target scope and effective mapping throughout session; unknown app clearly global. |
| TV long hold, release, repeated callbacks, subsequent deliberate hold | One open; release remains open; duplicates ignored; next deliberate invocation closes subject to draft handling. |
| Click all 13 buttons and cards | Correct selection; microphone explanation only; no Settings opening. |
| Edit single/double/long using presets, search, custom chord, clear, repeat | All in panel; valid choices only; correct slot changes. |
| Record with held modifiers, cancel with release pending, switch/close during recording | Existing neutral/drain semantics; no leaked events/late writes/second active monitor. |
| Save global and app-specific mappings; pinned slots; stale/deleted template; reset | Correct authority, unchanged unrelated slots, explicit conflict/error, correct default. |
| Cancel dirty draft; save failure; restart | No silent commit, no false success, successful save round trips. |
| Small laptop, large display, multiple displays, dark/light, accessibility | Legible adaptive UI, centered current display, all controls reachable. |
| Existing microphone short/long, normal shortcuts, BLE/HID reconnect | No changed voice or driver semantics; no stuck presses. |

Remote evidence: two review passes (feature/contract and regression/negative paths), actual governed Ready CI, no merge before applicable checks. Draft status is not a product test pass. Real macOS panel rendering, input capture permissions/focus, remote physical gestures and voice continuity require separate real-device verification; do not install or change TCC, driver, LaunchAgent or production process via CI. Record actual outcomes and unresolved checks; current plan is source audit only, no build or hardware tests run.

## Implementation checkpoint

- WP01: adaptive centered panel and deliberate invocation/release lifecycle implemented; fixed-coordinate callouts replaced by responsive cards and matching selected-button highlighting. Disabled gestures use a compact combined status line in overview to reduce vertical density; full controls remain in the inline editor.
- WP02: scoped edit snapshots/drafts, transactional canonical-file writes, frozen app/template, per-slot pin guards, action catalog shared with Settings, inline recorder reuse and unique capture ownership implemented. Overlay changes remain staged until Save; existing Settings retains its auto-save behavior. No Settings navigation or independent editor windows from overlay.
- WP03: behavioral source tests added to existing KeymapOverlayTests and MappingStoreRoutingTests, so existing settings-focused and hid-focused capability paths already include them. Existing shortcuts-focused covers the changed shared capture source. No CI catalog or runner changes. Compilation, CI execution and real-device acceptance still pending; source review is not a PASS for those checks.

## Pre-Ready source audit (two self-review passes)

- Pass 1: fixed suppressed-release rearming, unsaved single-binding toggle preservation, pending transition locking, right-column card access during editing, stale recorder callback generation and inline Escape fallback. Shared single-trigger normalization with Settings.
- Pass 2: checked protected voice behavior and existing recorder state machine, explicit active-template identity and failure paths; routed Settings per-button reset through the same scoped transaction (explicitly selected inactive templates allowed only through Settings reset). Normally open the nonactivating panel as key for keyboard navigation; if voice input is held or draining, do not proactively acquire key focus. Added conflict and inactive-template reset tests.
- These are source self-reviews, not independent reviewer sign-off, compilation or real-device evidence. macOS CI and hardware acceptance remain pending. No changes to BLE/audio/voice ownership mechanisms, driver installation, workflow or CI catalog.

## Post-audit concentrated remediation (R1–R3)

Previous Ready CI 46584044836 passed at 0818a0c only. New revision requires fresh CI.

- R1: one adaptive overview grid (2–4 columns), separate inline editor mode with selectable remote and fixed save bar, scroll reset on selected-button change; scope switch updates the overview and edit target together. Status-menu fallback opens the same console without overriding any TV mappings. Small displays may still scroll; 80% screen geometry retained.
- R2: passive overview, explicit focus request for action search/recording, dynamic voice ownership guard, key-window resignation cancels matching inline recording. External voice and regular remote operations relinquish the panel key lease before dispatch. Interrupted capture retains only owned release edges; stale request invalidated before monitor callbacks. Escape is available when panel has keyboard focus; passive overview uses explicit close or inspect toggle. Real device focus restoration and hardware event ordering remain acceptance requirements.
- R3: Settings gesture writes preserve hidden raw pinned template slots via shared store policy. Tests added for release-only cancellation, scope projection, responsive grid thresholds, focus denial and stale capture identity, and persistence of hidden template gesture after unlock/reload. Existing capability paths remain unchanged.

## R5 UI refinement and focus release

Earlier card typography (16/15/13pt) and 8pt padding/spacing were too dense. New 28pt panel title, 24pt editor title, 22pt gesture headings, 20pt card title, 18pt action, 14pt supporting text, 16pt card inset and grid gap. Column budget accounts for remote and padding; no font shrink, scrolling remains available. Selected remote uses indigo, fixed footer shows dirty state and typed save/error feedback. Inline recorder uses larger text; recording scrolls to top and returns to the gesture. Search completion, recording completion/cancellation, save/discard and navigation release the panel keyboard lease. Visual density, native material contrast, focus restoration and scroll behavior remain Mac acceptance checks.

## R4 input lifecycle closure

Cancelled modifier-only drains now wait for every owned key; inline cancel uses release-only draining, including Escape. Side-specific modifier conversion checks device-dependent flags with physical-state fallback. Inline lost-release recovery checks physical neutrality every two seconds only while cancelled/draining; no forced release or commit, existing Settings and voice recovery policies remain unchanged. Four new regression methods across R4/R5 plus strengthened width/typography assertions. Prior CI 46586714972 passed at f23e977; new HEAD requires fresh CI and Mac visual/input acceptance.

Final source check: narrow panels put scope controls on a separate row, close target is at least 44pt; waiting-for-neutral uses aggregate modifier state until both sides are physically released, then per-side conversion applies to owned events. Added regression for opposite-side pre-held modifiers. CI and real-device acceptance remain pending at new HEAD.

## U1–U4 physical-device feedback correction

Restore stable left/center/right physical remote layout in both overview and editing: only the selected card expands. Explicit dark graphite glass, #39D98A green fill/black label, white primary and light-gray secondary text, icon+label controls, no indigo. Context header shows captured application and actual write scope; missing app mapping creation is explicit, atomically clones global singles and gestures, and never overwrites an existing template. Voice card uses the shared voice presentation and runtime update authority for active shortcut switching, independent of per-app scope; microphone short no-op/long direct voice invariant retained. Native screenshot and hardware acceptance remain pending.

Voice completion: shared VoiceShortcutPresentation/VoiceShortcutStore authority for selection, add/edit/delete, name/binding validation, stale snapshot rejection and busy/runtime rollback feedback. Reuses existing voice recorder inline with request UUID and external-input interruption, no Settings navigation/sheet. Active configuration remains global, not a second application-specific voice registry. Ordinary gesture controls and recording buttons have icon labels and explicit green/black treatment; no native purple selected text. Added voice recording identity/navigation regression.

## Second real-device feedback: linked glass map and independent editor

Restore physical leader lines using card anchors and the same remote button centers as the remote renderer. Keep power as passive glyph only; move Up to left to balance 6+6 editable callouts. Cap the map width at 1120pt and center the application heading; preserve 80% panel geometry. Use ultra-thin system material with a 20% graphite tint, high contrast dark translucent callouts and green/black actions. Entire callout is a button. An independent same-window overlay on the selected side owns editing and fixed actions; it does not change map geometry. Short displays may scroll the entire map together; the editor may cover part of the central area on narrow screens. Global voice authority is bound at app launch and both UI entry points, rather than only on opening Settings; genuine busy/rollback/locked behavior is unchanged. Added tests for capped geometry, physical anchor positions, power exclusion, and startup/console binding. Fresh macOS CI and QA candidate required.

## Third device feedback: continuous editing and balanced large display layout

The normal focus-release path ordered the panel out then back in, explaining visible flicker during preset selection, save, recording completion and scope changes. Split ordinary editor text focus release (makeFirstResponder(nil), no window visibility changes) from actual external hardware/voice dispatch (existing nonactivating key-lease fallback retained). Ordinary edits may leave the panel key until AppKit transfers it or external input needs the lease; this requires device verification. Expand map progressively up to 1760pt, remote up to 300pt wide / 787.5pt tall, keep cards capped at 460pt, use surplus width for leader gaps and increase vertical card spacing. Preserve the glass style, measured anchors, fixed map, and same-window floating editor. Prior QA passed at 1c1907e but governed CI failed native-hid-focused (testSecureInputBLEPhysicalHTTAdoptsLivePureModifierHoldWithoutStickyShortDiscard expected idle, observed draining). No voice runtime or test timing change in this revision; new CI must establish result, not assume flakiness.

## Fourth device feedback: click-away, stable recording, runtime strip

Widen large map to 93% of panel width (cap 2200pt); retain card and remote limits. Keep editor fixed-height with an independently mounted recording overlay, no automatic scroll jump on normal capture cancellation. Status message row fixed; disable implicit editor animations. Click empty map/outer panel background to dismiss editor; click outside panel through lifetime-scoped local/global mouse monitors to request close. Do not consume external click, do not discard dirty draft: use same pending confirmation including voice drafts; internal editor blanks are not dismiss targets. Status strip uses read-only live HID/BLE/audio/permissions/secure-input/voice-lock facts; BLE standby distinguished from failure. No external probe or driver changes. Prior 2f146c3 governed CI passed; new native render and click/recording acceptance pending.

## Unified settings migration S1

Frozen map geometry is unchanged; gear opens a same-panel glass overlay. Existing preferences, installation repair, log/recording export and storage interfaces are reused; system device picker uses SystemAudioDeviceManager and refreshes status-menu authority. Native panels and active maintenance block dismissal. Menu Settings and Voice Settings route to the unified panel. Legacy implementation retained as a source/rollback reference until S2/S3 coverage and CI; no schema or driver changes. Import/clear operations require confirmation. Prior native-HID release failures remain open and must be audited independently of UI.

## Unified settings migration S2

Add application search (existing installed-app filtering), arbitrary application template creation, Active selection, reset/delete/preset confirmation, global reset, and edit selected Active template in the frozen map. Display captured foreground separately from edit target. Per-slot global pin/unpin uses the same dirty-draft transition gate and canonical store. Existing file schema and preset behavior retained. Legacy source remains until S3 test/route parity and native validation.

## S3 route cutover and verification boundary

New source is named SettingsUnifiedView.swift to stay within existing Settings*.swift CI classification; no catalog expansion. Application scanner/choice type extracted and legacy helper delegates. Removed old SettingsWindow.open call from production routing; source of old workspace/window remains until new route passes CI and native verification. Voice and settings contract tests now verify the live console and unified controls. Maintenance and exports inhibit dismissal while active. Latest pre-rename CI 46778877982 blocked before product compilation (V2_HOST_ACCEPTED_PLAN_BLOCKED); fresh accepted execution required.

## R1 transactional settings
Interactive template/pin/reset/scroll/import mutations write a candidate atomically before publishing; contextual button edits share the writer. Legacy load/migration and test fixture APIs remain. New templates inherit raw global gesture profiles. Failed writes surface in the settings UI. No power-specific behavior changed.

## R2 settings operation and HUD consolidation
Settings maintenance has one synchronous exclusive session gate through final device reprobe. Device state refreshes only while settings view is mounted. Status chips link to devices/installation/voice. Scan standard, system, and user Applications directories, use vertical maintenance controls. HUD forces dark appearance and graphite glass with 18/16pt typography; active confirmed recording and success green, pending/audio-ready-unconfirmed/draining amber, error red. Preserve the receiver-confirmed green contract and no input focus change. No change to power routing or frozen map geometry.

## R3 retirement
Removed SettingsView.swift and SettingsWindow.swift; retained ordinary and voice recording views in SettingsRecorderViews.swift without changing capture lifecycle. Migrated old navigation/voice contracts to current session and shared policy, including long-press action restoration. Updated exact HUD color assertions to the new semantic palette; prior run 46789966011 failed at the obsolete systemGreen assertion in hid-focused. New CI required. No power-specific change.

## Post-audit closure: configuration recovery
Future schema imports are rejected before normalization. Invalid/unreadable canonical data stays untouched on startup; temporary fallback is write-protected. Explicit recovery import preserves original bytes in a separate recovery file. Load/import share normalization and the canonical writer; compatibility setters retain their existing API for tests/legacy use and respect recovery protection. New duplicate names rejected without renaming historical templates; ambiguous preset overwrite rejected. Added regression tests for version, recovery, mirror and duplicate handling. No power-specific changes.

## Post-audit closure: settings feedback and routes
Clear operations return actual filesystem deletion/enumeration failures through the existing writer queues; UI reports partial failure. Active logs may regenerate after clear. HID/BLE links lead to component/permission maintenance, audio to device selector, voice to global editor. Menu audio and voice dispatch reject maintenance/modal overlap. Existing voice lock reason is displayed when available. Remaining release compiler and physical UI checks are native validation items.
