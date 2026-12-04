# RemoteOrbit v0.2.17

- Version: 0.2.17 (Build 46)
- Distribution: Universal 2 (arm64 + x86_64), macOS 13+
- Product baseline: PR #66, merged as a8bd758ae03629bc4af9796c27dd5421fd144d02. The final distribution source is the exact main commit stamped in the app and release tag.

## Interactive keymap console

- Centered full-size interactive remote mapping panel with inline editing, application-specific templates, and explicit save/discard navigation.
- Consolidated Settings replaces the legacy standalone settings window; includes audio devices, installation/permissions, logs, template management, configuration recovery and local product information.
- Responsive single/two-column layout keeps About below the other cards, preserves natural card heights and wraps long status text.
- Shared action and voice HUD centers the icon/title group and the state line, with readable typography and stable placement.
- Retains the existing LONG-only voice contract and power-key policy; improves capture cancellation and configuration write/recovery behavior.

## Verification

PR #66 candidate e9ba1f2 passed all 11 selected V2 lanes (680 test executions, possibly overlapping). Native component tests cover settings layout, HUD geometry and the Secure Input mid-hold release regression. A successful release build must additionally pass the exact-source full Swift tests, protocol self-tests, Universal 2 Release DMG build, metadata and code signature validation, and SHA-256 verification before publication. CI does not establish real-device or IME performance. The app retains the existing ad-hoc signing distribution model.
