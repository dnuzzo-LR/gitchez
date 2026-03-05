# Gitchez

An Emacs elisp package for managing GitHub Pull Requests and Issues for the current project, with local caching for performance and offline access.

## Features

- **PR & Issue Management:** Browse pull requests and issues for the repository detected from your local `.git/config`.
- **Smart Sync:** Uses HTTP ETags (`If-None-Match`) to check for updates without burning API rate limits. Sync status is shown inline ("Checking for updates...", "Syncing...", "Up to date").
- **Local Cache:** Responses are stored in a SQLite database at `~/.cache/gitchez/cache.db` for fast startup and offline access.
- **Keyboard & Mouse:** Full keyboard navigation plus mouse click selection and scroll wheel support.
- **Single Buffer Navigation:** List View in one buffer. Selecting an item displays the Detail View in a new buffer.

---

## Requirements

- Emacs 30.1 or later (built-in SQLite support required)
- [`plz`](https://github.com/alphapapa/plz.el) — async HTTP library

---

## Installation

The recommended way to install `gitchez` is via `use-package`. Add the following to your Emacs config:

```elisp
(use-package gitchez
  :load-path "path/to/gitchez"
  :config
  (setq gitchez-token "your-github-pat"))
```

You can also install directly from a local directory:

```
M-x package-install-file RET /path/to/gitchez/ RET
```

---

## Usage

### Starting Gitchez

Run `M-x gitchez` from any buffer inside a git repository. Gitchez detects the GitHub remote from `.git/config` and opens the List View for that repo.

You must set a GitHub Personal Access Token before use:

```elisp
(setq gitchez-token "ghp_...")
```

Or integrate with `auth-source`:

```elisp
(setq gitchez-token
      (auth-source-pick-first-password :host "api.github.com"))
```

### Keybindings

**List View** (`*gitchez: owner/repo*`):

| Key | Action |
|-----|--------|
| `RET` | Open Detail View for the selected item |
| `TAB` | Toggle between Pull Requests and Issues |
| `g` | Force re-sync (bypass cache) |
| `mouse-1` | Open Detail View for clicked row |
| `n` / `p` | Move to next / previous row |
| `q` | Quit / bury buffer |

**Detail View** (`*gitchez: PR #N*` / `*gitchez: Issue #N*`):

| Key | Action |
|-----|--------|
| `q` | Kill buffer and return to List View |
| `o` | Open item in browser (`browse-url`) |

---

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `gitchez-token` | `nil` | GitHub Personal Access Token |
| `gitchez-cache-file` | `~/.cache/gitchez/cache.db` | Path to the SQLite cache database |

---

## File Structure

```
gitchez/
├── gitchez.el          # Entry point, autoloads, user-facing commands
├── gitchez-api.el      # HTTP client, pagination, rate limit handling
├── gitchez-cache.el    # SQLite read/write, ETag management
├── gitchez-ui.el       # tabulated-list mode, detail view rendering
├── gitchez-repo.el     # .git/config parsing, repo detection
└── gitchez-pkg.el      # Package descriptor
```
