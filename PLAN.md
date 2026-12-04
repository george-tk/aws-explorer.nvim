# `aws-explorer.nvim` — Implementation Plan

An interactive AWS Explorer for Neovim inspired by **AWS Toolkit for VS Code**, **`Snacks.explorer`** (docked right-side fuzzy-searchable tree), and **`s3edit.nvim`** (live `s3://` buffer editing).

- **Repository**: `george-tk/aws-explorer.nvim`
- **Branching Strategy**:
  - `main` — stable releases only.
  - `dev` — all active development happens exclusively on `dev` until Phase 0–4 are complete, tested, and polished.
- **UI Engine**: **`snacks.nvim`** (`Snacks.picker` right-docked sidebar for AWS services + `Snacks.picker.explorer` for local Upload/Download + anchored inline tree input with live overwrite warnings).
- **Backend**: Pure Lua + **AWS CLI v2** (`vim.system` async execution, `--output json`, native support for `~/.aws/config`, SSO profiles, and `--endpoint-url`).
- **Local Test Emulator**: **Floci** (`floci/floci:latest` via Docker on `http://localhost:4566`).

---

## 1. Design Goals & UX Principles

1. **Snacks-Native Right Sidebar (`source = 'aws_explorer'`)**:
   - Built directly on `Snacks.picker` (`layout = { preset = 'sidebar', preview = false, layout = { position = 'right', width = 38 } }`), giving instant fuzzy search (`/`, `i`), icons, right-aligned virtual-text sizes, and first-class `RightPanel` integration (`Snacks.picker.get({ source = 'aws_explorer' })`).
   - Home-row Alt navigation (`<M-h/j/k/l>`) works in both Insert (search) and Normal (list) modes.
2. **One-Hand `h` / `l` Expand-Then-Select Model**:
   - In transfer pickers (Move `m`, Copy `c`, Upload `u`, Download `x`), `<CR>` is disabled (`<Nop>`) and **`l` / `<M-l>`** is the single progressive key:
     - On a **collapsed bucket/folder** -> expands it (cursor stays on the row).
     - On an **already-expanded bucket/folder** -> **selects** that folder (double-tap `ll` = open & select; `lj` = open & browse children).
     - On a **file** -> **selects** it (Upload: uploads that file; Move/Copy: picks that folder + file name with overwrite warning; Download: uses its parent folder).
   - `h` / `<M-h>` collapses an expanded node, or jumps to its parent.
   - Local Upload/Download reuses `Snacks.picker.explorer` docked in the right sidebar—zero custom filesystem browser code.
3. **Inline Tree Input with Live Overwrite Warnings**:
   - Naming/renaming (`a`, `A`, `n`, and the final name step of `m`, `c`, `u`, `x`) opens a 1-line floating box **anchored directly on the tree row** in the right sidebar, prefilled with the default name.
   - As you type (`TextChangedI`), it checks sibling names in that folder/directory—if the name collides, the border flips to `DiagnosticWarn` with an `OVERWRITES existing!` footer immediately.
4. **Service-Pluggable Tree Architecture (Scales to All AWS Services)**:
   - Services under `lua/aws-explorer/services/` implement `{ id, name, root_node, fetch_children, actions }` and keep raw CLI calls in `M.ops.*` (decoupled from UI for clean Floci testing).
   - Adding CloudWatch Logs, Secrets Manager, SSM Parameter Store, DynamoDB, SQS, Lambda, or EC2 requires zero new UI code—they automatically inherit fuzzy search, icons, inline input, and `RightPanel` docking.
5. **Safe by Default**:
   - `<CR>` / `o` / `l` in browse mode opens a **read-only preview**; explicit `e` is required to enter live `s3://` edit mode.
   - Destructive actions (`d`) require confirmation; `read_only = true` blocks all writes per profile/preset.

---

## 2. Project Structure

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
│       ├── config.lua              # Defaults (drawer position/width, profiles/presets, s3 opts)
│       ├── state.lua               # Active profile, region, endpoint_url, read_only
│       ├── cli.lua                 # Async vim.system AWS CLI v2 runner + resolve_bin + error/SSO detection
│       ├── health.lua              # :checkhealth aws-explorer (nvim, snacks, aws cli, profiles, floci)
│       ├── ui/
│       │   ├── drawer.lua          # Snacks.picker sidebar (main AWS explorer + docked S3/local pickers)
│       │   ├── inline_input.lua    # Anchored 1-line tree input with live overwrite collision warning
│       │   ├── popup.lua           # Floating metadata inspector (K) & help modal (?)
│       │   └── icons.lua           # Nerd Font + nvim-web-devicons resolver + byte formatter
│       └── services/
│           ├── init.lua            # Service registry (S3 first; extensible for future services)
│           └── s3.lua              # S3 tree provider, preview, live s3:// edit, M.ops.* CRUD
└── tests/
    ├── minimal_init.lua            # Headless test bootstrap
    ├── run.lua                     # Zero-dependency headless test runner
    ├── test_cli.lua                # CLI arg building, error classification, profile state
    ├── test_inline_input.lua       # Inline input collision detection & submit/cancel
    ├── test_drawer.lua             # Tree building, expand/collapse, pick-mode behavior
    └── test_s3_floci.lua           # Full live CRUD integration tests against Floci
```

---

## 3. Local Testing Environment (Floci)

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

```lua
require('aws-explorer').setup({
  profile = 'floci',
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

---

## 4. Phased Implementation Roadmap

### Phase 0: Project Scaffolding, Floci Harness & Core CLI Runner
- [x] Add `docker-compose.yml` for Floci and `scripts/seed-floci.sh`.
- [x] Implement `config.lua`, `state.lua`, and `cli.lua` (async `vim.system`, `resolve_bin()` fallback, JSON parsing, SSO/error classification).
- [x] Implement `health.lua` (`:checkhealth aws-explorer`).
- [x] Add headless test runner (`tests/run.lua`) + `tests/test_cli.lua`.

### Phase 1 & 2: Snacks-Native Right Sidebar, S3 Browse, Inspect & Live Edit
- [x] `ui/icons.lua`, `ui/popup.lua`, `services/init.lua`.
- [x] Rebuild `ui/drawer.lua` on `Snacks.picker` (`source = 'aws_explorer'`, right-docked sidebar, fuzzy search, `<M-h/j/k/l>`, profile `P` & region `G` switchers, `[LOCAL]`/`[RO]` header badges).
- [x] S3 lazy bucket/prefix listing with pagination (`… Load more objects`) and right-aligned sizes.
- [x] Metadata popup (`K`), yank URI/ARN (`y`/`Y`), read-only preview (`<CR>`/`o`/`l`/`p`), explicit live `s3://` edit (`e` + `:w` upload).

### Phase 3: Full S3 CRUD with Docked Snacks Pickers & Inline Tree Input
- [x] Programmatic S3 CRUD ops (`M.ops.*`) & live Floci integration test suite (`tests/test_s3_floci.lua`).
- [x] `ui/inline_input.lua` anchored on the tree row with live sibling overwrite warnings (`TextChangedI`).
- [x] In-place rename (`n`) directly in the tree.
- [x] Docked S3 pick-mode in `drawer.lua` for Move (`m`) and Copy (`c`) with `l`/`<M-l>` expand-then-select + inline naming.
- [x] Docked `Snacks.picker.explorer` for local Upload (`u` — files or whole open folders `--recursive`) and Download (`x`) with `l`/`<M-l>` expand-then-select + inline naming.
- [x] Update `:checkhealth aws-explorer` to verify `snacks.nvim`.

### Phase 4: Personal Neovim Config Integration & Polish
- [x] Wire `aws_explorer` into `~/.config/nvim/lua/utils/layout.lua` (`RightPanel` mutual exclusivity alongside `Snacks Explorer`, `sqmeow`, `OpenCode`, etc.).
- [x] Statusline helper (`require('aws-explorer.statusline').component()`) for `lualine`.
- [x] Resolve & cache IAM role / account identity (`aws sts get-caller-identity`) per profile for multi-profile clarity (`W` whoami popup / statusline).
- [x] Smooth `aws sso login` flow when a profile's SSO token expires (floating `Snacks.terminal`, concurrent deduplication, auto-retry) + in-place `P` Profiles/SSO Accounts/Roles switcher + local Floci profile wizard.
- [x] Polish `README.md` and add vimdoc (`doc/aws-explorer.txt`).
- [ ] Merge `dev` -> `main` for `v0.1.0` when ready.

### Phase 5: Future AWS Services (Pluggable Snacks Tree Providers)
Each service plugs into `services/init.lua` and automatically inherits fuzzy search, right-docked Snacks sidebar, `<M-h/j/k/l>`, inline input, and `K` inspection:
1. **CloudWatch Logs**: Log groups -> streams -> preview/tail in editor buffer.
2. **Secrets Manager & SSM Parameter Store**: Hierarchical `/path/tree` browsing, masked preview with reveal toggle, `e` live edit (`:w` updates value).
3. **DynamoDB**: Tables -> key schema inspection, scan/query preview, item JSON editor.
4. **SQS**: Queues with message counts, peek/send/purge messages.
5. **Lambda**: Functions -> config/env inspection, invoke with JSON payload buffer, upload ZIP via docked `Snacks.explorer`.
6. **EC2 / ECS**: Running instances/services, copy IPs, launch SSM Session Manager terminal.

### Backlog / Tech Debt
- [ ] **Favorites / Pinning (`f` in `P`)**: Pin frequently used accounts/roles to the top of the `P` switcher (persisted in `stdpath('state')`).
- [ ] **Environment Color Coding**: Auto-tint winbar red/amber for `prod` accounts (excluding `nonprod`/`preprod`) with optional auto read-only lock (`󰌾`).
- [ ] **Export Active Ephemeral Role to Terminal (`:AwsExplorer env`)**: Copy `export AWS_ACCESS_KEY_ID=...` / inject into bottom terminal so CLI & Terraform share the active ephemeral role (full `granted` replacement).
- [ ] **SSO Pagination (`nextToken`)**: Loop `aws sso list-accounts` and `list-account-roles` when an org has >100 accounts.
- [ ] **Deep Search Pagination**: Optional background pagination beyond 1,000 keys per bucket in `s3.fetch_search_index`.

---

## 5. Keymap Reference

### Main AWS Explorer (`source = 'aws_explorer'`)
| Key | Context | Action |
|---|---|---|
| `l` / `<M-l>` / `<CR>` / `o` | Service / Bucket / Prefix | Expand or collapse node |
| `l` / `<M-l>` / `<CR>` / `p` | Object | Read-only preview in editor window |
| `h` / `<M-h>` | Any node | Collapse expanded node, or jump to parent |
| `e` | Object | Open in editable `s3://` buffer (`:w` syncs) |
| `n` | Object / Prefix | In-place rename right in the tree |
| `K` | Bucket / Object | Floating metadata popup |
| `a` | S3 root / Bucket / Prefix | Create bucket (root) or folder/prefix (inline input) |
| `A` | Bucket / Prefix | Create new file (inline input) and open in `s3://` buffer |
| `u` | Bucket / Prefix | Upload local file or open folder via docked `Snacks.explorer` |
| `d` | Object / Prefix / Bucket | Download to local folder via docked `Snacks.explorer` |
| `D` | Object / Prefix / Bucket | Delete (with confirmation) |
| `m` / `c` | Object / Prefix | Move or Copy via docked S3 pick-mode sidebar |
| `y` / `Y` | Bucket / Object | Yank `s3://` URI / Yank ARN |
| `/` / `i` | Explorer | Fuzzy search loaded tree in Snacks input |
| `r` / `R` | Any node | Refresh current node / Refresh all |
| `P` / `G` | Explorer | Switch AWS profile / Switch region |
| `?` / `q` | Explorer | Help popup / Close explorer |

### Docked Transfer Pickers (`m`, `c`, `u`, `x`)
| Key | Action |
|---|---|
| `l` / `<M-l>` | Collapsed folder/bucket -> expand; Already-open folder/bucket or file -> **select** (opens inline name input) |
| `h` / `<M-h>` | Collapse expanded folder, or jump to parent |
| `a` | Create new folder (or bucket at S3 root) via inline input |
| `/` / `i` | Fuzzy search |
| `<CR>` | Disabled (`<Nop>`) |
| `q` / `<Esc>` | Cancel and return to AWS Explorer |
