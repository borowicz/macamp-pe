# App Sandbox spike

This standalone XcodeGen project is a Stage 0 diagnostic harness. It does not modify production MacAmp entitlements or behaviour.

## Requirements

- macOS 14 or later
- Xcode 16 or later
- XcodeGen 2.46.0 or later (install with `brew install xcodegen`)

`project.yml` is the source of truth. The generated `MacAmpSandboxSpike.xcodeproj` is intentionally ignored by Git to avoid committing generated project files and merge conflicts.

Generate it manually from the repository root:

```bash
xcodegen generate --spec SandboxSpike/project.yml --project SandboxSpike
```

## Build and static signature validation

From the repository root:

```bash
bash SandboxSpike/verify-build.sh
```

The script generates the Xcode project from YAML, builds the app and embedded XPC service/child executable, verifies nested code signatures, and checks the signed entitlement plists.

Default DerivedData directory: `/tmp/MacAmpSandboxSpikeDerivedData`.

Launch:

```bash
open /tmp/MacAmpSandboxSpikeDerivedData/Build/Products/Debug/MacAmpSandboxSpike.app
```

## Runtime probe

Prepare a test folder outside the app container containing at least one regular file.

1. Launch the app and select **Choose folder and run XPC probe**.
2. Confirm the service can enumerate the selected folder.
3. Confirm the parent-directory probe reports whether access is denied. A successful listing of the parent is a failure of the intended scope assumption and must be investigated.
4. Confirm the child process cannot read the original selected file.
5. Confirm the child can read the sample staged into the XPC service's own Application Support container.
6. Confirm the staged sample is capped at 64 KiB.

The parent-directory test is an empirical assertion, not an assumption. Record the observed result for each supported macOS version.

## Persistent bookmark probe

1. Click **Save persistent read-only bookmark**.
2. Select a test folder.
3. Quit the app completely.
4. Relaunch the app and click **Resolve saved bookmark**.
5. Confirm the bookmark resolves, scoped access starts, the directory can be enumerated, and stale bookmark data is refreshed when necessary.

The persistent app-scoped bookmark is distinct from the temporary interprocess bookmark used for the XPC handoff.

## Activity Monitor and signature checks

- In Activity Monitor, enable the **Sandbox** column and inspect the app, `ResourceProbeService` and `SandboxProbeChild`.
- Inspect the signed entitlements with `codesign -d --entitlements :- <path>`.
- The app should have App Sandbox, selected read-only access and app-scoped bookmarks.
- The XPC service should be sandboxed and have neither network client nor network server entitlement.
- The child should have only App Sandbox and inheritance entitlements. Base entitlement injection is disabled for this target because Xcode's `get-task-allow` conflicts with sandbox inheritance; this intentionally prevents attaching a debugger to the child under SIP.

## Results log

Do not mark Stage 0 complete until a macOS build and runtime test have been run. Record:

| macOS | Xcode | XcodeGen | Build | XPC folder read | Parent access | Child original read | Child staged read | Persistent bookmark | Activity Monitor |
|---|---|---|---|---|---|---|---|---|---|
| Pending | Pending | Pending | Not run | Not run | Not run | Not run | Not run | Not run | Not run |

This execution environment cannot run Xcode or macOS App Sandbox. Static project-spec checks are not a substitute for runtime validation.
