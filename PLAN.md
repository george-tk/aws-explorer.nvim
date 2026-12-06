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
4. **Continuous `h` / `l` Zoom Axis & Minimalist Design (Applies to All Services)**:
   - Navigation flows on one seamless horizontal axis with zero extra back-keys:
     **`Accounts / Profiles` ⇄ `Services Home` ⇄ `Service View` ⇄ `Resource Children` ⇄ `Picker / Editor`**
     - `l` / `<M-l>` / `<CR>` zooms in (activate account/role → enter service → expand resource → open picker/editor).
     - `h` / `<M-h>` zooms out (close picker back to exact sidebar row → collapse/parent → Services Home → Accounts / Profiles).
   - Services under `lua/aws-explorer/services/` implement `{ id, name, root_node, fetch_children, keymaps, ... }` and keep raw CLI calls in `M.ops.*`.
   - **Universal Verb Grammar**: Every service and picker shares the same key meanings (`l`/`<CR>` open/primary, `h` back/close, `K` full metadata details popup at `zindex=200`, `a` add/create, `n` rename, `D` context-aware delete/purge/clear, `y`/`Y` yank, `r` refresh, `/` filter, `?` full plain-English help popup, `x` action palette).
   - **Unified Adaptive Right Panel + Bottom Preview (`ui/drawer.lua`)**:
     - **One docked right panel for every service**: Narrow (`38` cols) for Accounts and Services Home; automatically widens in-place (`wide_width = 0.72`, cycleable via `z`) for any service declaring `M.columns` (S3, SQS, and all upcoming services) with aligned multi-column expandable trees, pixel-aligned `winbar` column headers (`↑`/`↓` arrows), and direct `1`–`N` / `S` column sorting.
     - **Built-in Toggleable Bottom Preview (`p`, default ON per service)**: Uses the bottom 45% of the right panel for live syntax-highlighted previews (S3 files with binary/size guards & JSON pretty-print, SQS pure JSON message bodies, Secrets, CloudWatch logs, EC2/RDS/Lambda details). Spatial `<C-j>` moves your real Vim cursor into the preview pane to scroll & visual-yank; `<C-k>` returns to the tree; `<C-h>`/`<C-j>` pass through to your editor/bottom terminal. Zero separate floating pickers.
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

### Phase 5: Multi-Service Expansion (Unified Adaptive Right Panel + Bottom Preview)
All services share the single adaptive-width docked right panel (`ui/drawer.lua`) with multi-column expandable trees (`M.columns`, `1`–`N` / `S` sorting, `z` width zoom) and a toggleable bottom preview pane (`p`, default ON per service, spatial `<C-j>`/`<C-k>` cursor navigation & visual yank, zero separate floating pickers).

#### Phase 5A: Shared Primitives, Unified Picker & Services Home Menu
- [x] **Services Home → Per-Service View** in `ui/drawer.lua` (`active_service` in-place view swap, fluid `h` zoom-out to Services Home → Accounts/Profiles, `:AwsExplorer [service]` direct jump).
- [x] **Unified Adaptive Right Panel + Bottom Preview**: Auto-widening `snacks_layout_box` (`wide_width = 0.72`, `z` zoom), aligned multi-column trees (`ui/table_picker.lua` helpers, `1`–`N` / `S` direct sort), toggleable bottom preview (`p`, `default_preview = true`, `<C-j>`/`<C-k>` spatial cursor navigation), and two-step `<Esc>` search.
- [x] **S3 Unified Upgrade**: Multi-column expandable tree (`Name | Last Modified | Size | Storage`), debounced cached bottom preview with binary/size guards & `jq` JSON pretty-printing, `page_size = 1000`.
- [x] **Dynamic `svc.keymaps` binder** driving buffer-local per-service keymaps, context-aware `?` help, and `x` fuzzy Action Palette (`read_only` aware).
- [x] **`config.services`** ordered enable list (`{ 's3', 'sqs', ... }`) + service glyphs in `ui/icons.lua`.
- [x] **`ui/buffer_editor.lua`**: Reusable scratch-buffer editor + `BufWriteCmd` `:w` write-back (with `sensitive = true` zero-disk mode).
- [x] **`ui/metrics.lua`**: Batched CloudWatch `get-metric-data` sparkline & stats dashboard (`1`–`5` timeframes, `s` stat cycle, `r` refresh, `a` 30s auto-refresh).

#### Phase 5B: SQS *(First New Service — Unified Right Panel)*
- [x] Multi-column expandable queue tree (`Name | Timestamp | Details | Size`) with live `visible · in-flight` counts and warning-highlighted `DLQ:<N>` badge (shown only when linked DLQ has unresolved messages), expanding into **`Messages`**, **`Sent History`**, **`Templates`**.
- [x] Pure pretty-printed JSON body in the bottom preview pane (`<C-j>` to scroll/yank, `<C-k>` back to tree) with unified verb grammar (`l`/`<CR>`/`s` edit & send, `h` collapse/back, `t` save as template, `n` rename template, `a` add queue/template, `y`/`Y` yank, `D` context-aware delete/purge/clear, `K` metadata popup, `r` re-poll/refresh).
- [x] Strict `profile + region + queue_name` separated `history` + `templates` store (`0600` perms) + nested-object JSON composer.
- [x] `d` **DLQ Redrive** (`start-message-move-task` + progress); `g` **Go to linked DLQ**; `M` **Queue Metrics**; `K` full attributes/tags.

#### Phase 5C: Secrets Manager
- [x] Multi-column secrets tree (`Name | Last Changed | Rotation | Status`) with virtual `/` prefix folders, `pin_top` folder grouping, and CloudTrail-safe metadata scrolling.
- [x] Progressive `l` reveal in the bottom preview pane (1st `l` fetches memory-only & renders key-preserving masked JSON / masked plaintext; 2nd `l` unmasks; auto-re-masks on row change or `h`); `c` copy raw value & `C` **Copy JSON Key** fuzzy picker (both with 30s clipboard auto-clear).
- [x] `e` edit secret (`ui/buffer_editor.lua`, `sensitive = true` zero disk persistence → `put-secret-value`); `E` edit secret settings (description, KMS key, tags); `v` **Version History & `:diffthis`**; `o` rotate; `u` restore; `a`/`D` create/delete; `K` inspect; `y`/`Y` yank name/ARN.

#### Phase 5D: CloudWatch (Logs, Live Tail, Insights, Alarms & Auto-Structured Log Table)
- [x] Add `cli.stream()` + `ui/log_viewer.lua` (pure-Lua auto-structuring parser for JSON/NDJSON, logfmt `k=v`, and semi-structured text logs; `v` `table`/`raw`/`json` views, `<CR>`/`K` row details, `L` level filter, `/` in-memory search, `<Space>` pause/resume tail, `s` save, plus `:AwsExplorer logview` for any local raw log buffer).
- [x] Multi-column CloudWatch panel (`Name | Ret. / State | Stored / Metric | Last Event`) with Log Groups (expand → newest-first Log Streams) + `Alarms` (sorted `ALARM` first).
- [x] `l` structured log table / alarm state history in bottom preview; `t` **Live Tail** (`aws logs tail --follow`); `f` server-side `filter-log-events`; `Q` **Logs Insights** query buffer; `M` alarm **Live Braille Metric Chart**; `T` retention; `D` delete; `K`/`y`/`Y` raw JSON & yank.
- [x] Export `cloudwatch.open_log_group()` / `tail_log_group()` for Lambda & RDS.

#### Phase 5E: EC2 (Sessions, Bastion Port Forwarding, Metrics & Security Groups)
- [x] Add `cli.terminal()` (interactive bottom-panel `Snacks.terminal` with `config.ec2.terminal_opener` hook, active profile/region/endpoint, ephemeral SSO role creds, and per-instance session re-focus) + `session-manager-plugin` & `ssh` check in `:checkhealth`.
- [x] Upgrade `ui/metrics.lua` with pure-Lua Unicode Braille (`U+2800`) 2×4 high-res 2-column chart grid, 6 timeframes (`15m`/`1h`/`3h`/`6h`/`24h`/`7d`), live 30s auto-refresh countdown, and `v` Braille/compact toggle.
- [x] Multi-column EC2 panel (`Name | State | Type | IP / Rules`) with instances at depth 0 + `Security Groups` folder (inbound/outbound rules table in bottom preview).
- [x] `l`/`M` **Live Instance Metrics** (CPU, Network, EBS, StatusCheck + auto-detected `CWAgent` mem/disk); `s` **SSM Shell Session** (bottom terminal); `c` **Connect / Run** (SSM Shell, 1s Live `btop`/`htop`/`top` over SSM, SSH, EC2 Instance Connect, SSM Run Command); `f` **SSM Port Forward** (local or remote bastion + active tunnel tracker); `b` Start/Stop/Reboot; `o` Console Output; `D` Terminate (type exact ID); `K`/`y`/`Y` inspect & yank.

#### Phase 5F: Lambda
- [ ] Tree: Functions (runtime + memory/timeout meta) → `Environment Variables`, `Aliases & Versions`, `Event Source Mappings`, `Logs`.
- [ ] `i` **Invoke Function** (persisted JSON payload buffer → Response JSON + decoded `LogResult` tail + duration/billed/memory).
- [ ] `t` **Tail Logs** (`/aws/lambda/<fn>`); `e` edit env vars (`ui/buffer_editor.lua`); `c` download & browse deployed code; `M` **Function Metrics**; `K`/`p` config; `D` delete; `y`/`Y` yank name/ARN.

#### Phase 5G: RDS (Instances, Clusters, Metrics, Logs, Snapshots & `sqmeow.nvim` Tunnel)
- [ ] Tree: `DB Instances` (auto-expanded) & `DB Clusters` (Aurora) with engine icons, status badges, class/version meta.
- [ ] `c` **Connect / Tunnel**: (1) EC2 SSM bastion port-forward to `localhost:<port>` + copy `sqmeow.nvim`-ready connection URI; (2) interactive `psql`/`mysql` terminal; (3) IAM DB auth token (`T` quick copy).
- [ ] `M` **DB Metrics** (CPU, connections, memory, storage, IOPS, latency); `t` DB log files (`ui/log_viewer.lua` + CloudWatch export link); `s`/`a` list & create snapshots; `b` start/stop/reboot; `K`/`p` card; `y`/`Y` yank endpoint/ARN.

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
