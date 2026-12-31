# Strata Files for macOS 15

This fork builds [Strata Files](https://github.com/cristipufu/strata-files) for macOS 15.4 and later on Apple
silicon. Upstream needs macOS 26. Everything here runs on GitHub Actions: no server, no Mac left on.

- **Install**: download `Strata.dmg` from the [latest release](../../../releases/latest) and follow the notes there.
- **Updates**: installed copies update themselves from this repository's releases. On its second launch the app asks
  whether to check once a day; Settings ▸ General changes the answer and can install updates without asking. Strata
  Files ▸ Check for Updates… checks at once.

## Branches

- `macos15-backport` (the default branch) is upstream plus this fork's changes. Releases are built from it.
- `main` is upstream's `main` as it was when the fork was made. Nothing here uses it.

## What differs from upstream

- `Package.swift` and `Resources/Info.plist` target macOS 15.4, the first release whose Swift runtime has what the
  code relies on (isolated deinitializers).
- Code that uses an API macOS 15 lacks is wrapped in `if #available(macOS 26, *)` with a fallback:
  Liquid Glass panels use a material (`Sources/Strata/Compatibility`), and Apple Intelligence features report
  that this Mac doesn't support them, which hides them the way upstream hides them on an Intel Mac.
- It adds features of its own, in `Sources/Strata/Additions` and `Sources/Strata/Transfers/ArchiveUpdate.swift`:
  - **Archives can be changed.** Inside a ZIP, 7z or TAR (gz, bz2, xz, lzma) open as a folder, things can be pasted,
    dropped, renamed, made and deleted. A file edited in another app is offered back to the archive. RAR stays read-only.
  - **Edit Sidebar…** (View menu, or right-click the sidebar) renames, reorders and hides any row, changes icons and
    makes sections of your own.
  - **Settings ▸ General ▸ Instead of Finder** opens folders from other apps here, takes over Finder's windows, opens the
    app at login and can keep Finder quit.

  Their text is in `macos15/Localization`, apart from upstream's.
- `Resources/Info.plist` points Sparkle at this repository's appcast (`SUFeedURL`) and at this fork's update key
  (`SUPublicEDKey`).
- `scripts/build.sh` can sign without the hardened runtime (`STRATA_HARDENED_RUNTIME=0`), which a self-signed
  certificate needs.
- Upstream's workflows are removed. This fork's are `.github/workflows/macos15-*.yml`.

## Workflows

| Workflow | When | What |
| --- | --- | --- |
| **macOS 15 sync** | four times a day, or by hand | Asks upstream for its latest release and merges it if this branch lacks it. Then, if the branch's code has no release yet, calls the release workflow. |
| **macOS 15 release** | from a sync, or by hand | Builds with the macOS 26 SDK, launches the build on macOS 15, signs the update, publishes a GitHub Release with `appcast.xml`. With `publish` off it stops before publishing. |
| **macOS 15 launch** | from a release | Starts the build on a Mac with macOS 15. |
| **macOS 15 availability report** | by hand | Lists every use of an API macOS 15.4 lacks, in all modules at once, and the SF Symbols the code names. |

A release is `v<upstream version>-macos15.<build>`, where the build number is the number of commits on the branch.
Sparkle compares build numbers, so a fix made here reaches installed copies even when upstream's version is the same.

The app is built for Apple silicon only. The runner that compiles it is an Intel one, because GitHub is often short
of Apple silicon Macs and drops a job that has waited a quarter of an hour for one. The `MACOS15_BUILD_RUNNER`
variable (or the release workflow's `runner` choice) moves the build to `macos-26` or `xcode-27`.

Two checks stand between a build and a release:

1. The build job looks up each framework and symbol the app's executables require in the macOS 15.4 SDK. Anything
   missing would keep the app from opening, so it stops the release. This needs no Mac with macOS 15.
2. **macOS 15 launch** starts the app on macOS 15 and opens every view. It needs an Apple silicon runner. A launch
   that fails stops the release. When GitHub has no Mac for it within a quarter of an hour, the release goes out on the
   first check alone and its notes say so: otherwise a shortage at GitHub would hold updates back for as long as it
   lasts. Re-run the cancelled launch from its page, within a week, to try the same build later.

If such a release misbehaves, install the one before it from the releases page by hand, and turn off automatic
updates in the app's settings until there is a newer one.

A sync that finds no free Mac to build on fails and is tried again by the next one. A commit pushed here by hand
needs no run of its own either: any commit that changes what a release is made of is released by the next sync.

### When a sync fails

The sync opens an issue ("macOS 15: the build needs a hand") and publishes nothing. It closes the issue itself
once a release goes out.

- **The merge conflicts.** Upstream changed lines this fork also changed. Merge by hand:
  `git fetch upstream --tags && git merge v1.2.3`, resolve, keep `.github/workflows` as this branch has it, write
  the tag into `macos15/UPSTREAM_VERSION` and push. The next sync releases it, or run **macOS 15 release** now.
- **The build fails.** Upstream started using something macOS 15 lacks. Run **macOS 15 availability report** for
  the full list, add the `#available` checks and push.
- **The launch on macOS 15 fails.** The build is fine but the app misbehaves there; the artifact of the **macOS 15
  launch** run holds its log and a picture of the screen.

GitHub turns a scheduled workflow off after 60 days without a commit to the repository and says so by email. Turn
it back on in the Actions tab.

## Secrets

| Secret | What |
| --- | --- |
| `SPARKLE_ED_PRIVATE_KEY` | The EdDSA key that signs updates. Its public half is `SUPublicEDKey` in `Resources/Info.plist`. |
| `MACOS15_CERT_P12`, `MACOS15_CERT_PASSWORD` | A self-signed code-signing certificate. |

The certificate isn't Apple's: Gatekeeper still treats the app as unnotarized, which is why the first launch needs
Open Anyway. What it gives is a signature that stays the same from build to build. macOS ties privacy grants (Full
Disk Access, Desktop and Documents), keychain items and the archive service's container to the signature, and an
ad-hoc signature changes with every build.

GitHub can't show a secret again. If the update key is lost, make a new pair, put the public half in `Info.plist`,
and install the next release by hand once: installed copies trust only the old key. If the certificate is lost,
macOS asks for the privacy grants again after the first update signed with a new one.

```sh
# A new update key: the secret is the base64 of the 32-byte seed, the public key goes into Info.plist.
openssl genpkey -algorithm ed25519 -outform DER -out key.der
tail -c 32 key.der | base64 | gh secret set SPARKLE_ED_PRIVATE_KEY
openssl pkey -inform DER -in key.der -pubout -outform DER | tail -c 32 | base64
rm key.der
```

## Building on your Mac

`scripts/build.sh` works as upstream describes. It needs Xcode 26.4 or later, for the macOS 26.4 SDK, which means
a Mac running macOS 26: on macOS 15 use the workflows. A build made this way has no version and never updates itself.
