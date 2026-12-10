# Releasing the macOS app

A release is a tag `vX.Y.Z` and a GitHub release with these assets, built by
`.github/workflows/release.yml` (modelled on the Linux app's and switchboard-core's: keep them
alike):

| Asset | What |
|---|---|
| `Switchboard-<version>.zip` | `Switchboard.app`, universal (Apple silicon and Intel), macOS 26 or later; signed with a Developer ID and notarized when the repository has the secrets ([Signing](#signing)), ad-hoc signed otherwise |
| `SHA256SUMS` | the zip's SHA-256, for `shasum -a 256 -c` |

The release notes say how to install it (and, for a build that isn't notarized, how to open it
the first time) and list the changes.

## Versions

SemVer, independent of switchboard-core's, the Linux app's and Android's. A release build's
version is the planned one (`VERSION`, which `bin/build` writes into `Info.plist`); its build
number is the commit count. A local build without `VERSION` takes the last tag's version.

`scripts/next-version.sh` (the same script as switchboard-core's and the Linux app's) works out the
next version from the commit subjects since the last final tag (`-rc.N` tags don't count):

| Commits since the last release | Before 1.0 | From 1.0 |
|---|---|---|
| any breaking change: `type!:` or a `BREAKING CHANGE:` footer | minor | major |
| `feat` | minor | minor |
| `fix`, `perf`, `refactor`, any other prefix or none | patch | patch |
| only `docs`, `test`, `style`, `chore`, `ci` | nothing to release | nothing to release |

Most of this repository's commits have no prefix, so `auto` gives a patch release unless a
commit says `feat:` or a breaking change; pick **minor** or **major** by hand when a release
deserves it. The notes list the counted commits under Breaking, Features, Fixes and Other.

## Cutting a release

1. **Check by hand** with a build of that commit (`bin/build && open build/Switchboard.app`):
   the Welcome screen, connecting to a server, a chat.
2. **Run the release** from `master` (the workflow refuses any other branch). On GitHub, open
   **Actions → Release → Run workflow**, keep the branch on **master**, then pick:
   - **bump:** `auto` (the table above), or force `patch`, `minor` or `major`.
   - **prerelease:** a release candidate `X.Y.Z-rc.N`, marked pre-release and never "latest".

   From a terminal, the same run is:
   ```sh
   gh workflow run release.yml -R Sh1d0w/switchboard-macos --ref master -f bump=auto -f prerelease=false
   gh run watch -R Sh1d0w/switchboard-macos
   ```

The run:

1. **Plan:** refuses any branch but `master`, works out the version and the notes, and refuses
   a 0.x version. "Nothing to release" ends the run green.
2. **Test and build:** calls `build.yml` at that exact commit as that version: `swift test`, the
   universal build, a check that the app's `Info.plist` says the planned version, then the zip
   (notarized and stapled when the secrets are set).
3. **Publish:** writes `SHA256SUMS`, creates a **draft** release with the notes, uploads the
   two files, downloads them back and compares them byte for byte (and runs `sha256sum -c`),
   then publishes: latest, or pre-release for an rc.

Publishing creates the tag at the planned commit, so a failed run leaves no tag behind. The run's
summary shows the version, the notes, the zip's SHA-256 and whether it was notarized.

**The first release, v1.0.0.** There is no tag yet, so `auto` would give `0.1.1`. Run the first
release with **bump: major** (the plan refuses any 0.x version): `v1.0.0-rc.1` first if you want
a candidate (prerelease on), then a run with prerelease off, which gives `v1.0.0`.

```sh
gh workflow run release.yml -R Sh1d0w/switchboard-macos --ref master -f bump=major -f prerelease=false
```

## Signing

Without these repository secrets the app is ad-hoc signed and macOS blocks its first launch
(the release notes then say how to allow it):

| Secret | What |
|---|---|
| `MACOS_CERT_P12` | A Developer ID Application certificate with its key, exported as .p12, then base64 |
| `MACOS_CERT_PASSWORD` | The .p12's password |
| `MACOS_SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER`, `NOTARY_KEY_P8` | An App Store Connect API key (the .p8's contents) for `notarytool` |

The release passes them to `build.yml` (`secrets: inherit`); only the signing and packaging steps
read them, never the tests.

## A run failed

Re-running is safe. "Re-run all jobs" and "Re-run failed jobs" both build the same commit, and
nothing is tagged until the last step.

| Where | What to do |
|---|---|
| **Plan**: "Run Release from master" | Start it from `master`. |
| **Plan**: "would be a 0.x release" | Run with **bump: major** (the first release). |
| **Plan**: shallow clone, or a tag that isn't `vX.Y.Z` | Fix or delete that tag (`git push --delete origin <tag>`). |
| **Test and build**: a test fails | A real failure at that commit. Fix it on `master` and start a new run (a re-run tests the same commit). The failing lines are the job's annotations. |
| **Test and build**: signing or notarization | Check the secrets above; Apple's notary service can also be slow or down: re-run failed jobs. |
| **Draft / upload / verify the draft** | Re-run failed jobs. The draft is found and reused, and its assets are overwritten (`--clobber`). |
| **Publish**: the tag points at another commit | Something tagged by hand in between. Delete the release and the tag, then start a new run. |
| "The tag exists without a release" | Someone pushed the tag by hand. If it's at the right commit, delete it (`git push --delete origin vX.Y.Z`) and re-run. The run creates it again. |
| A stale draft for a version no longer planned | `gh release delete vX.Y.Z -R Sh1d0w/switchboard-macos --yes`. A draft has no tag, so nothing else changes. |

**A bad published release:** never reuse its version. Fix it on `master` and release the next
patch. Delete the bad release and its tag only if nobody installed it yet.
