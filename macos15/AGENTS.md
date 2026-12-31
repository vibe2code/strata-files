# This fork: notes for coding agents

This branch is upstream Strata Files plus the changes that make it run on macOS 15.4 (see `macos15/README.md`).
Upstream's `AGENTS.md` still describes the code. Where it and this file disagree about the fork's own work, this
file wins.

## The one rule: stay mergeable

Every upstream release is merged into this branch by a workflow. A line this fork changes is a line that can conflict,
so change as few of upstream's lines as possible:

- Put new code in new files: `Sources/Strata/Compatibility/` for what macOS 15 lacks, `Sources/Strata/Additions/` for
  this fork's own features, `macos15/` for tooling. A call site gets a one-line change that calls into them.
- Don't reformat, rename, reorder or "improve" upstream code, and don't fix upstream's bugs here: report them upstream.
- Don't add to or change upstream's text. `Localization/en.json` records each string's file and line, and upstream
  regenerates it: leave it and the other language files alone, even though edits here shift those lines. Text of this
  fork's features is `forkText("…")`, translated in `macos15/Localization/ru.json` (the owner reads Russian). Run
  `python3 macos15/localize.py --check` after changing any.
- Don't touch upstream's tests, docs, website or `AGENTS.md`.
- `.github/workflows/` holds only this fork's `macos15-*.yml`. The sync keeps it that way, and has to: the token a
  workflow runs with may not push a change to a workflow file.

## Making upstream code work on macOS 15

The deployment target is macOS 15.4 and the SDK is macOS 26, so the compiler names every API macOS 15 lacks.

- Gate it: `if #available(macOS 26.0, *) { … } else { … }`, or add `, #available(macOS 26.0, *)` to an existing
  `guard`. Mark a function or type that only makes sense on macOS 26 `@available(macOS 26.0, *)` and gate its callers.
- Give macOS 15 the nearest native behavior, not a stub that does nothing visible. Existing fallbacks:
  `Glass.surface()` for `NSGlassEffectView`; `SplitAccessories` for `NSSplitViewItemAccessoryViewController` and the
  split view item's accessory lists; `AIModel.status` answers `.deviceNotEligible`, which makes every Apple
  Intelligence feature take the path upstream wrote for a Mac that can't run the model.
- A class can't inherit from a class macOS 15 lacks. Inherit from what both have and wrap it on macOS 26, as
  `NativeSplitAccessory` wraps a bar.
- The compiler can't see everything: an SF Symbol that macOS 15 doesn't have draws nothing, Objective-C only warns
  about a missing API, and a system library (`libarchive`, `libcurl`, `sqlite3`) can lack a function. The
  availability report workflow lists the symbols; check the others by hand when upstream touches them.

## Building and checking

- This Mac may not be able to build (it needs Xcode 26.4 or later and several gigabytes). The workflows are the
  build: **macOS 15 availability report** lists every missing `#available` in all modules at once, in about a
  quarter of an hour, and **macOS 15 release** with `publish` off builds the app and launches it on a macOS 15 runner
  without publishing anything.
- The app is for Apple silicon only: add no Intel build, and no code for one. Compiling happens on Intel runners only
  because GitHub is often short of Apple silicon ones; the launch needs an Apple silicon runner. When it gets
  none, the release goes out on the check against the macOS 15.4 SDK alone (`macos15/check-imports.py --sdk`).
- The artifact of **macOS 15 launch** holds a picture of the app's window on macOS 15. Look at it after a change to
  anything visible: macOS 15 has no Liquid Glass, and a layout that leans on it can look wrong while every check passes.
- Before running a build on someone's Mac, check whether Strata Files is installed or running there (`pgrep`, `mdfind`):
  a test copy shares its bundle ID, so it reads and writes the same preferences. `CFFIXED_USER_HOME` gives it files of
  its own, but not preferences. With the owner's consent, quit their copy, `defaults export dev.strata.app` first and
  `defaults import` it after. Never delete that domain otherwise.
- A release is published only by **macOS 15 release** (by hand) or **macOS 15 sync** (on its schedule). Installed
  copies update to it. After a change of the fork's own, see the build launch on macOS 15 before publishing it: in
  **macOS 15 launch**, or on a Mac with macOS 15 if GitHub has none.

## Commits

Upstream's style: `Area: what changed, in the user's terms`. Use `macOS 15:` as the area for the fork's own work.
