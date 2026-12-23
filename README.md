# Pully

A tiny Mac menu bar app that pulls and pushes one GitHub repository for you.

| Menu item | What it does |
|-----------|--------------|
| **Status…** (⌘S) | Checks GitHub, then shows your current branch, your changed files, and how many commits you are behind or ahead. It never changes your files. |
| **Pull** (⌘L) | Fetches and fast-forwards your local clone to the latest base branch (usually `main`). Uncommitted edits are stashed and reapplied automatically. |
| **Push…** (⌘P) | Asks for a commit message, sends every changed file to a new `pully/…` branch on GitHub, opens a pull request into the base branch, and (by default) merges it right away. Your local clone stays on `main` throughout. |
| **Settings…** (⌘,) | Choose the repository (from a drop-down of all your GitHub repositories), its local folder, the base branch, and a few options. |

## Requirements

- macOS 13 Ventura or later
- Xcode (or the Xcode command-line tools plus the macOS SDK) to build
- Git (`/usr/bin/git` from the command-line tools is fine; Homebrew's git is used if present)
- GitHub access: **either** the [GitHub CLI](https://cli.github.com) signed in (`gh auth login`), **or** a personal access token with the `repo` scope pasted into Settings

## Build and install

```bash
./build.sh install
```

That runs `xcodebuild`, copies `Pully.app` into `/Applications`, and launches it. To build without installing:

```bash
./build.sh
```

or call `xcodebuild` yourself:

```bash
xcodebuild -project Pully.xcodeproj -scheme Pully -configuration Release -derivedDataPath build build
```

The app lands in `build/Build/Products/Release/Pully.app`. It is signed ad hoc, so no Apple developer account is needed.

## First run

Settings opens automatically the first time.

1. **GitHub.** If you use the GitHub CLI, there's nothing to do. Otherwise paste a token and click **Save**. The token is kept in your login keychain.
2. **Repository.** Pick your writing repository from the drop-down.
3. **Local clone.** Click **Choose…** to point at the folder you already clone into, or **Clone…** to have Pully clone it for you.
4. **Base branch** fills in from the repository's default branch.

Turn on **Launch Pully at login** if you want it there every morning.

## How Push and Pull work together

Your local clone always stays on `main`. Push never switches branches: it builds a commit straight from your changed files, sends it to a branch on GitHub named like `pully/studio-imac-20261218-093012`, and opens a pull request for it.

By default, **Merge the pull request right away** is on. Pully squash-merges each pull request as soon as it opens, deletes its branch, and fast-forwards your `main`, which leaves your folder clean and up to date. A Push from one Mac followed by a Pull on another behaves like a plain `git push` / `git pull`, and every change still has a pull request on GitHub as a record.

If you turn that setting off, pull requests stay open for you to review and merge on GitHub. Your edits stay in your folder as uncommitted changes on `main` until then. Pushing again while the pull request is open adds only your newer edits to it. Once it's merged, Pull brings `main` up to date and your folder becomes clean.

## Notes

- Pully uses whatever git authentication you already have. For HTTPS remotes it also hands git your GitHub token for each fetch, pull, push, or clone, so they work even without a credential helper. SSH remotes use your SSH keys and agent as usual.
- Because each build is signed ad hoc, macOS may ask once after a rebuild whether Pully can read its keychain item. Click **Always Allow**. (If you use the GitHub CLI and leave the token field blank, the keychain isn't involved.)
- Errors from git or GitHub appear in an alert with git's own output, so you can finish up in Terminal if something needs a hand-resolved conflict.
- Successful pulls and pushes post a notification and show a one-line summary at the top of the menu.
