# Release, Signing, Auto-Update & CI/CD

## 1. How In-App Auto-Update Works

Jarvis implements a pure Swift auto-updater (`native/Updater.swift` & `native/UpdateInstall.swift`) with defense-in-depth verification:

1. **Check**: Checks `latest.json` 90 seconds after launch, every 6 hours, on system wake (debounced), and manually from the menu bar or **Settings → 通用**.
2. **Ed25519 + SHA-256 Verification**: Downloads the `.app.tar.gz` update archive in the background and verifies its raw bytes against the Ed25519 public key compiled into `native/UpdaterKey.swift` **before** extracting anything to disk.
3. **Archive & Bundle Hardening**:
   - Inspects `tar -tzf` and `tar -tvzf` to reject absolute paths, `..` traversal, multiple roots, or symlinks escaping the `.app` bundle.
   - Verifies `CFBundleIdentifier == work.gtio.jarvis`, strict SemVer upgrade (`new > current`), executable presence, `codesign --verify --deep --strict`, and matching Apple Team ID (when installed bundle is Developer ID signed).
4. **Busy-Aware Idle Guard**:
   - Automatic background restarts **never** occur while a voice call is active, a Coding Agent task is running, a permission/clarification card is waiting for the user, the window is open, or the screen is actively awake.
   - Silent restart runs only after the screen sleeps/locks cleanly with zero active work for at least 60 seconds.
   - Manual **立即更新并重启** warns and asks explicit confirmation if a voice call or Coding Agent turn is active.
5. **Atomic Swap & Rollback**: Stages onto the same volume as `Jarvis.app`, performs a two-rename atomic swap (restoring the previous `.app` automatically if the second rename fails), refreshes LaunchServices, and relaunches cleanly via a detached PID-wait helper.

## 2. CI/CD Pipeline (`.github/workflows/build.yml`)

- **Pull Requests & Feature Branches**: Run `ci` (`npm run check`, `npm test`, `npm run test:native`, ad-hoc `npm run app`). Zero signing secrets are exposed.
- **Main Branch**:
  - Docs-only changes (outside `APP_PATHS`) do not trigger a release.
  - Formal releases are **disabled by default** until you explicitly enable `ENABLE_AUTO_RELEASE = true`.
  - When enabled, pushes to `main` touching app paths automatically bump the `patch` version + monotonic `CFBundleVersion`, build, Developer ID sign, Apple notarize, staple, package `.dmg` + `.app.tar.gz` + Ed25519 signature, verify both the **mounted DMG** and **unpacked `.app.tar.gz`**, assemble `latest.json`, and publish the GitHub Release + Git Tag.
  - `workflow_dispatch` on `main` lets you choose `patch` or `minor`.
  - **Safe Retries**: Git Tags are created last (only after all artifacts pass verification). If a release run fails partway, re-running reuses the already-bumped untagged version without skipping version numbers or publishing partial releases.

## 3. Enabling Formal Releases (Setup Checklist)

1. **Create a protected GitHub Environment named `release`** restricted to branch `main`.
2. **Generate or store Jarvis's dedicated Ed25519 updater keypair** (never reuse another app's updater key):
   ```bash
   node scripts/sign-update.mjs keygen /tmp/jarvis-updater-key.json
   ```
   - Put the printed `publicKeyBase64` in `native/UpdaterKey.swift`.
   - Store the full JSON contents of the private key file in GitHub Environment secret `UPDATER_SIGNING_PRIVATE_KEY` (and in your password manager), then delete the temporary file.
3. **Add the 6 Apple Developer ID secrets** to the `release` environment:
   - `APPLE_CERTIFICATE` (base64 `.p12`)
   - `APPLE_CERTIFICATE_PASSWORD`
   - `APPLE_SIGNING_IDENTITY` (`Developer ID Application: ... (TEAMID)`)
   - `APPLE_ID`
   - `APPLE_PASSWORD` (App-Specific Password)
   - `APPLE_TEAM_ID`
   *(CI automatically fetches and verifies Apple's Developer ID G2 Intermediate CA into the login keychain before signing.)*
4. **Optionally set repository variable `MACOS_RUNNER`** if using a custom macOS 26+ Apple Silicon runner (defaults to `macos-26`).
5. **Flip repository variable `ENABLE_AUTO_RELEASE` to `true`** when you are ready for `main` pushes to ship official releases.

## 4. Private vs. Public Repository Distribution

- **While the repository is private**: GitHub Release assets (`latest.json` and `.app.tar.gz`) return HTTP `404` to unauthenticated clients. **Never embed a GitHub token into the app binary.** During private testing, the updater handles `404` quietly without error spam; you can test end-to-end updates locally by setting `JARVIS_UPDATE_MANIFEST_URL=http://127.0.0.1:<port>/latest.json` (or hosting `latest.json` + `.app.tar.gz` on a private test server).
- **Once the repository is public**: Default manifest URL `https://github.com/gtoxlili/jarvis/releases/latest/download/latest.json` and release assets become publicly reachable with zero client changes.
