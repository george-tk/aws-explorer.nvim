# `aws-explorer.nvim` — Implementation Plan

An interactive AWS Explorer for Neovim inspired by **AWS Toolkit for VS Code**, **`sqmeow.nvim`** (right-side drawer UX & navigation), and **`s3edit.nvim`** (seamless remote buffer editing).

- **Repository**: `george-tk/aws-explorer.nvim`
- **Branching Strategy**:
  - `main` — stable releases only.
  - `dev` — all active development happens exclusively on `dev` until Phase 0–3 are complete, tested, and polished.
- **Backend**: Pure Lua + **AWS CLI v2** (`vim.system` async execution, `--output json`, native support for `~/.aws/config`, SSO profiles, and `--endpoint-url`).
- **Local Test Emulator**: **Floci** (`floci/floci:latest` via Docker on `http://localhost:4566`).

---

## 1. Design Goals & UX Principles

1. **Right-Side Explorer Drawer (like `sqmeow.nvim`)**:
   - Docked on the right (`botright vertical <width>split`, configurable `left` | `right`).
   - Window buffer locking (`winfixbuf = true`) so accidental `:edit` or jumps never hijack the explorer window.
   - Nerd Font icons for AWS header, active profile/region, services, S3 buckets, folders/prefixes, and file types (with optional `nvim-web-devicons` / `mini.icons` integration).
   - Familiar tree keymaps: `<CR>` / `o` / `l` expand or open, `h` collapse or jump to parent, `r` refresh node, `?` floating keymap help, `q` close.
2. **Non-Blocking Async Everywhere**:
   - Every AWS CLI call runs asynchronously via `vim.system` with an inline loading indicator (`󰔟 loading...`) on the expanding node.
   - Never freeze the Neovim UI on slow networks or large buckets.
3. **Service-Pluggable Tree Architecture**:
   - S3 is the flagship Phase 1–3 service, but the drawer renders generic tree nodes backed by a service registry (`lua/aws-explorer/services/`), making CloudWatch, Secrets Manager, DynamoDB, SQS, and Lambda drop-in additions later.
4. **Safe by Default**:
   - Destructive operations (delete bucket, recursive prefix delete, overwrite on save) always prompt for confirmation.
   - Read-only mode flag per profile/preset for production accounts.

---

## 2. Target Project Structure

```text
aws-explorer.nvim/
├── PLAN.md
├── README.md
├── docker-compose.yml              # Local Floci AWS emulator (port 4566)
├── scripts/
│   └── seed-floci.sh               # Seeds sample buckets, prefixes, and files into Floci
├── lua/
│   └── aws-explorer/
│       ├── init.lua                # Public API: setup(), open(), close(), toggle()
│       ├── config.lua              # Defaults (drawer position/width, icons, endpoints, keymaps)
│       ├── state.lua               # Active profile, region, endpoint_url, expanded nodes, cache
│       ├── cli.lua                 # Async vim.system AWS CLI v2 runner + error/SSO detection
│       ├── health.lua              # :checkhealth aws-explorer (aws cli, version, profiles, floci)
│       ├── ui/
│       │   ├── drawer.lua          # Right-side tree buffer, rendering, highlights, keymaps
│       │   ├── popup.lua           # Floating metadata inspector (K) & help modal (?)
│       │   └── icons.lua           # Nerd Font + devicons/mini.icons resolver
│       └── services/
│           ├── init.lua            # Service registry (S3 first; extensible for future services)
│           └── s3.lua              # S3 tree nodes, pagination, preview, buffer edit, CRUD
└── tests/
    ├── minimal_init.lua            # Headless mini.test bootstrap
    ├── test_cli.lua                # Unit tests for CLI arg building & JSON/error parsing
    ├── test_drawer.lua             # Unit tests for tree expand/collapse/render
    └── test_s3_floci.lua           # Integration tests against local Floci container
```

---

## 3. Local Testing Environment (Floci)

All S3 features will be developed and verified against **Floci** before touching real AWS accounts.

### `docker-compose.yml`
```yaml
services:
  floci:
    image: floci/floci:latest
    container_name: aws-explorer-floci
    ports:
      - "4566:4566"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
```

### Local Profile / Endpoint Preset
The plugin will support named endpoint presets in `setup()` (and respect `AWS_ENDPOINT_URL`):
```lua
require('aws-explorer').setup({
  profiles = {
    floci = {
      endpoint_url = 'http://localhost:4566',
      region = 'us-east-1',
      env = {
        AWS_ACCESS_KEY_ID = 'test',
        AWS_SECRET_ACCESS_KEY = 'test',
      },
    },
  },
})
```

### Prerequisite Check
- Install **AWS CLI v2** locally (verified via `:checkhealth aws-explorer`).
- `scripts/seed-floci.sh` will populate realistic fixtures: multiple buckets, nested folder hierarchies (`logs/2026/12/`), JSON/YAML/CSV/Markdown/plain-text files, and an empty bucket for deletion testing.

---

## 4. Phased Implementation Roadmap

### Phase 0: Project Scaffolding, Floci Harness & Core CLI Runner
- [x] Add `docker-compose.yml` for Floci and `scripts/seed-floci.sh`.
- [x] Implement `config.lua` and `state.lua` (profile, region, `endpoint_url`, read-only flag, node cache).
- [x] Implement `cli.lua`:
  - Async `cli.run(args, opts, cb)` via `vim.system`.
  - Injects `--profile`, `--region`, `--endpoint-url`, `--output json`, and preset env vars.
  - Parses JSON stdout cleanly; detects expired SSO/credential errors and surfaces actionable messages.
- [x] Implement `health.lua` (`:checkhealth aws-explorer`).
- [x] Add headless test harness + `tests/test_cli.lua`.

### Phase 1: Right-Side Explorer Drawer & Context Switcher
- [x] Implement `ui/drawer.lua`:
  - Docked right panel (`botright vertical 38split`), `buftype = 'nofile'`, `filetype = 'aws-explorer'`, `winfixbuf = true`.
  - Header showing active `[profile | region]` (and `[LOCAL: floci]` badge when using a custom endpoint).
  - Tree renderer with expand/collapse chevrons (`` / ``), Nerd Font icons, extmark highlights, and inline loading spinners.
  - Core navigation keymaps: `<CR>` / `o` / `l` (toggle/open), `h` (collapse or jump to parent), `r` (refresh node), `R` (refresh all), `?` (help), `q` (close).
- [x] Profile & Region switcher (`P` for profile from `~/.aws/config` + configured presets, `G` for region).
- [x] User commands: `:AwsExplorer [open|close|toggle|profile|region]`.
- [x] Unit tests in `tests/test_drawer.lua`.

### Phase 2: S3 Explorer — Browse, Inspect & Edit in Buffer
- [x] List buckets (`aws s3api list-buckets`) under the `S3` service root node.
- [x] Lazy-expand buckets and prefixes (`aws s3api list-objects-v2 --bucket <bkt> --prefix <pfx> --delimiter / --max-keys <page_size>`).
  - Pagination support via a selectable `… Load more objects` node using `NextContinuationToken`.
  - Display human-readable object sizes (`12.4 KB`) as virtual text on the right.
- [x] Metadata popup (`K` on bucket or object):
  - Shows size, `LastModified`, `ETag`, `ContentType`, `StorageClass`, ARN, and `s3://bucket/key`.
- [x] Clipboard helpers: `y` yanks `s3://bucket/key`, `Y` yanks ARN (`arn:aws:s3:::bucket/key`).
- [x] Read-only preview (`p`): opens object in an unlisted scratch buffer in the main editing window with auto-detected filetype (JSON, YAML, SQL, CSV, etc.).
- [x] Live buffer editing (`<CR>` / `e` on text objects):
  - Downloads object to a managed buffer named `s3://<bucket>/<key>`.
  - Hooks `BufWriteCmd` so `:w` uploads changes back to S3 (`aws s3 cp - s3://...`), with confirmation prompt and status notification.
  - Guard against opening huge or binary files without confirmation.

### Phase 3: S3 Explorer — Full CRUD Operations
- [ ] **Create bucket** (`a` on S3 root): prompts for bucket name (validates DNS-compliant naming) and runs `s3api create-bucket`.
- [ ] **Create folder / prefix** (`a` inside bucket or prefix): creates zero-byte trailing-`/` marker object (`s3api put-object`).
- [ ] **Create new empty file** (`A` inside bucket or prefix): creates object and opens it in an editable `s3://` buffer.
- [ ] **Upload file / directory** (`u` on bucket or prefix): prompts for local path (with file completion), runs `aws s3 cp` (or `--recursive` for dirs), refreshes target prefix.
- [ ] **Download object / prefix** (`x` or `g` on object/prefix): prompts for local destination directory (defaulting to `cwd` or configurable `download_dir`), runs `aws s3 cp` (recursive for prefixes).
- [ ] **Delete** (`d` on object, prefix, or bucket):
  - Single object: confirm `y/N` -> `s3api delete-object`.
  - Prefix (folder): confirm with object count warning -> `aws s3 rm --recursive`.
  - Bucket: require typing the bucket name to confirm -> `aws s3 rb` (with optional `--force` prompt if non-empty).
- [ ] **Rename / Move & Copy** (`m` move/rename, `c` copy): prompts for destination key/bucket, runs `aws s3 mv` / `aws s3 cp`, refreshes source & destination nodes.
- [ ] **Filter / Search** (`/`): quick filter on loaded nodes or bucket prefix search.
- [ ] End-to-end integration test suite (`tests/test_s3_floci.lua`) exercising every CRUD action against Floci.

### Phase 4: Neovim Ecosystem Integration & Polish
- [ ] Optional integration with `snacks.picker` / `telescope` for fuzzy-finding buckets and keys.
- [ ] Statusline helper API (`require('aws-explorer.statusline').component()`) exposing active profile, region, and endpoint for `lualine`.
- [ ] Integration guide for personal Neovim dotfiles (registering `aws-explorer` as a `RightPanel` alongside `sqmeow.nvim`, `Snacks Explorer`, and `OpenCode`).
- [ ] Handle `aws sso login` flow cleanly when a profile's SSO session has expired.
- [ ] Polish `README.md`, vimdoc (`doc/aws-explorer.txt`), and merge `dev` -> `main` for `v0.1.0`.

### Phase 5: Future AWS Services (Post-`v0.1.0`)
Because `drawer.lua` delegates to `services/`, each service below plugs into the same explorer tree:
1. **CloudWatch Logs**: Browse log groups -> log streams -> inspect / filter / live-tail logs in a buffer.
2. **Secrets Manager & SSM Parameter Store**: Browse secrets/parameters, masked preview with toggle reveal, edit & update value.
3. **DynamoDB**: List tables, inspect key schema, scan/query items, edit JSON items.
4. **SQS**: List queues, view approximate message counts, peek/send/purge messages.
5. **Lambda**: List functions, inspect config/env vars, invoke with JSON payload buffer, jump to log group.
6. **EC2 / ECS**: Inspect running instances/services, copy IPs, start SSM Session Manager terminal.

---

## 5. S3 Drawer Keymap Reference (Planned Defaults)

| Key | Context | Action |
|---|---|---|
| `<CR>` / `o` / `l` | Service / Bucket / Prefix | Expand or collapse node |
| `<CR>` / `o` / `l` | Object | Read-only preview in editor window |
| `e` | Object | Open object in editable `s3://` buffer (`:w` syncs) |
| `h` | Any node | Collapse expanded node, or jump to parent |
| `p` | Object | Read-only preview in editor window |
| `K` | Bucket / Object | Floating metadata details popup |
| `a` | S3 root / Bucket / Prefix | Create bucket (root) or folder/prefix |
| `A` | Bucket / Prefix | Create new file and open in buffer |
| `u` | Bucket / Prefix | Upload local file or directory |
| `x` | Object / Prefix | Download to local filesystem |
| `d` | Object / Prefix / Bucket | Delete (with confirmation) |
| `m` | Object / Prefix | Move / rename |
| `c` | Object | Copy to another key or bucket |
| `y` / `Y` | Bucket / Object | Yank `s3://` URI / Yank ARN |
| `r` / `R` | Any node | Refresh current node / Refresh all |
| `P` / `G` | Drawer | Switch AWS profile / Switch region |
| `?` | Drawer | Show keymap help popup |
| `q` | Drawer | Close drawer |
