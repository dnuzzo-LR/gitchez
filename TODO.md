# Gitchez — Build TODO

A step-by-step checklist for building the `gitchez` package from scratch.

---

## 1. Project Scaffold

- [X] 1.1 Create the `gitchez/` directory structure with all `.el` files as empty stubs
- [X] 1.2 Write `gitchez-pkg.el` with package metadata (name, version, dependencies)
- [X] 1.3 Add `;;; autoload` comments and `provide` forms to each file
- [X] 1.4 Verify the package loads cleanly with `M-x load-file` on `gitchez.el`

---

## 2. Repository Detection (`gitchez-repo.el`)

- [X] 2.1 Write a parser for `.git/config` to extract the `remote "origin"` URL
- [X] 2.2 Handle both SSH (`git@github.com:owner/repo.git`) and HTTPS URL formats
- [X] 2.3 Expose `gitchez-repo-current` — returns `"owner/repo"` string or signals an error if not in a git repo
- [X] 2.4 Test against repos with multiple remotes (should prefer `origin`)

---

## 3. Cache (`gitchez-cache.el`)

- [X] 3.1 Add `emacsql-sqlite` as a dependency and open/create the database at `~/.cache/gitchez/cache.db` on load
- [X] 3.2 Run the `CREATE TABLE IF NOT EXISTS responses ...` migration on first connection
- [X] 3.3 Write `gitchez-cache-get repo resource` — returns `(etag data)` or `nil` if not cached
- [X] 3.4 Write `gitchez-cache-set repo resource etag data` — upserts a row and updates `last_synced`
- [X] 3.5 Write `gitchez-cache-clear repo` — deletes all rows for a given repo (useful for force-refresh)
- [X] 3.6 Test read/write round-trip and confirm `last_synced` timestamps are correct

---

## 4. GitHub API Client (`gitchez-api.el`)

- [X] 4.1 Write `gitchez-api--request url callback` — base async `plz` wrapper that attaches `Authorization` and `If-None-Match` headers
- [X] 4.2 Handle HTTP 304: call `callback` with cached data, no cache write
- [X] 4.3 Handle HTTP 200: parse JSON, write to cache with new ETag, call `callback` with fresh data
- [X] 4.4 Handle rate limiting: parse `X-RateLimit-Reset` header, display reset time in status line, block further requests until reset
- [X] 4.5 Implement pagination: follow `Link: <url>; rel="next"` headers, accumulate pages in memory, write to cache only after all pages are fetched; discard partial data on interruption
- [X] 4.6 Implement the four endpoint wrappers:
  - [X] `gitchez-api-get-pulls repo callback`
  - [X] `gitchez-api-get-issues repo callback`
  - [X] `gitchez-api-get-pull repo number callback`
  - [X] `gitchez-api-get-issue repo number callback`
- [X] 4.7 Test with a live repo: verify 200 → cache write, then immediate re-fetch returns 304

---

## 5. List View (`gitchez-ui.el`)

- [X] 5.1 Define `gitchez-mode` as a major mode derived from `tabulated-list-mode`
- [X] 5.2 Set up columns: `#`, `Title`, `Author`, `Labels`, `Updated` with appropriate widths
- [X] 5.3 Write `gitchez-ui--render-list entries` — populates `tabulated-list-entries` and calls `tabulated-list-print`
- [X] 5.4 Add a header status line showing sync state and counts (e.g. `Checking for updates… | 23 open PRs | 14 open Issues`)
- [X] 5.5 Bind `TAB` to toggle between PRs and Issues, re-fetching and re-rendering as needed
- [X] 5.6 Bind `RET` and `mouse-1` (`down-mouse-1`) on a row to open the Detail View
- [X] 5.7 Bind `g` to force a sync (bypass ETag, discard cache for current repo/resource)
- [ ] 5.8 Test keyboard navigation, column sorting, and mouse click on rows

---

## 6. Detail View (`gitchez-ui.el`)

- [X] 6.1 Write `gitchez-ui-show-detail item` — creates or switches to a `*gitchez: PR #N*` / `*gitchez: Issue #N*` buffer
- [X] 6.2 Fetch detail data via `gitchez-api-get-pull` / `gitchez-api-get-issue` (with caching)
- [X] 6.3 Render title, body (convert markdown to plain text), and metadata (labels, assignees, milestone)
- [X] 6.4 Render comments list with author, timestamp, and body for each comment
- [X] 6.5 Bind `q` to kill the detail buffer and return to the List View buffer
- [X] 6.6 Bind `o` to open the item in the browser via `browse-url`
- [ ] 6.7 Test rendering of PRs/issues with long bodies, multiple labels, and many comments

---

## 7. Entry Point (`gitchez.el`)

- [X] 7.1 Write `M-x gitchez` — the main entry point; detects repo, opens or switches to the List View buffer, and triggers an initial sync
- [X] 7.2 Add `;;;###autoload` cookie to `gitchez` command
- [X] 7.3 Define all user-facing `defcustom` variables (`gitchez-token-store-key`, etc.) with docstrings
- [X] 7.4 Require all submodules in dependency order

---

## 8. Polish & Edge Cases

- [X] 8.1 Handle running `gitchez` outside of a git repo — show a clear error message
- [X] 8.2 Handle network failures gracefully — fall back to cached data and display a warning
- [X] 8.3 Handle empty results (repo with no open PRs or issues) — show a friendly empty state
- [X] 8.4 Ensure the package byte-compiles cleanly with no warnings (`M-x byte-compile-file`)
- [X] 8.5 Add docstrings to all public functions

---

## 9. Packaging

- [X] 9.1 Confirm `gitchez-pkg.el` lists all dependencies with minimum version numbers
- [X] 9.2 Verify the package installs correctly from a local directory via `package-install-file`
- [X] 9.3 Write a basic `README` usage section covering `M-x gitchez` and keybinds
- [X] 9.4 Tag an initial `v0.1.0` release

---

## 10. Transient

- [X] 10.0 Fetch and expose assignee and milestone fields from existing REST API responses
- [X] 10.1 Add keybinding to open a single transient covering both column visibility (toggle `#`, Title, Author, Assignee, Milestone, Labels, Updated) and active filters (filter by assignee, milestone, label; clear all)
- [X] 10.2 Save and load named views (column visibility + active filters) to disk; switch between views with `completing-read`

## 11. Cherry Picker

- [X] 11.0 Add a session-scoped commit list (a buffer-local or global list of `(sha short-msg)` pairs) that persists for the Emacs session
- [X] 11.1 Extend `TAB` cycling to include the Commits view as a third tab (PRs → Issues → Commits), rendering the commit list as a `tabulated-list` with columns `SHA`, `Message`, `Source PR`
- [X] 11.2 On the PR list, bind a key (e.g. `a`) to fetch all commits for the selected PR via the GitHub API (`GET /repos/{owner}/{repo}/pulls/{number}/commits`), append them to the commit list (deduplicating by SHA), and display a minibuffer confirmation of how many were added
- [X] 11.3 On the commit list, bind `d` to remove the commit at point from the list (single-item removal)
- [X] 11.4 On the commit list, bind `D` to clear the entire commit list after a `yes-or-no-p` confirmation prompt
- [X] 11.5 On the commit list, bind `x` to run `git cherry-pick` on all listed commits in order (oldest-first), reporting success or surfacing any conflict output in a `*gitchez-cherry-pick*` buffer
