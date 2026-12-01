# Releasing HeyMate

Releases are cut from the owner's Mac with one command:

```bash
heymate/script/release_local.sh
```

It releases the current `origin/main` commit, never local edits. It builds in a
persistent clone at `~/Library/Caches/HeyMateRelease`, apart from the shared
checkout, and keeps Xcode's build cache there, so only changed code compiles.
It runs every step and check the GitHub release workflow runs: universal
build, Developer ID signing, Pi harness and agent runner checks, notarizing and
stapling both the app and `HeyMate.dmg`, Gatekeeper checks, the Sparkle
signature and `appcast.xml`. It shows the release notes and asks before it
uploads anything.

Options:

| Option | Effect |
|---|---|
| `--yes` | Publish without asking |
| `--no-publish` | Do everything except the upload; files stay in `~/Library/Caches/HeyMateRelease/work/dist` |
| `--build-only` | Build and verify only; no Apple or GitHub calls |

The version is the marketing version plus one more than the newest tag's build
number (`v1.0.103` → `v1.0.104`). The GitHub workflow numbers the same way.

## One-time setup

1. **Developer ID certificate.** "Developer ID Application" for team
   `7YQZYBU8Y7` in the login keychain. The first signing asks for keychain
   access; choose Always Allow.
2. **Notary credentials.** Save them once under the profile `heymate-notary`.
   With an App Store Connect API key (Users and Access › Integrations › Team
   Keys, role Developer):

   ```bash
   xcrun notarytool store-credentials heymate-notary --key /path/to/AuthKey_XXXX.p8 --key-id XXXX --issuer ISSUER-UUID
   ```

   Or with an Apple ID and an app-specific password from account.apple.com
   (the tool asks for the password):

   ```bash
   xcrun notarytool store-credentials heymate-notary --apple-id YOUR_APPLE_ID --team-id 7YQZYBU8Y7
   ```

3. **Sparkle key.** HeyMate's EdDSA private key in the login keychain. The
   script refuses to publish if it does not match the app's `SUPublicEDKey`,
   because installed copies would reject the update.
4. **Tools.** `brew install create-dmg`, `gh auth login`, and Rosetta (the
   Intel copy of the agent harness is prepared with Intel Node).

## Fallback

The GitHub Actions "Release" workflow still works. Run it by hand from the
Actions tab when this Mac is unavailable. It no longer runs on every merge to
`main`.

## Notes

- The Mac must be awake and unlocked; signing uses the login keychain.
- Local builds use this Mac's Xcode, which can be newer than CI's.
- After publishing, update the website changelog and check that
  https://sayheymate.com serves the new download.
