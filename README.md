# aws-explorer.nvim

An interactive, Snacks-native AWS Explorer for Neovim inspired by **AWS Toolkit for VS Code**, **`Snacks.explorer`**, and **`s3edit.nvim`**.

- **Docked Right Sidebar** (`Snacks.picker`) with clean borderless tree UI, Nerd Font / devicons, 1-line winbar, and on-demand bottom fuzzy search (`/` / `i`).
- **AWS IAM Identity Center (SSO) Portal Mirror**: Browse `Portal -> Account -> Role` without cluttering `~/.aws/config`. Uses ephemeral STS role credentials (`aws sso get-role-credentials`) with silent role refresh, automatic browser `aws sso login` on portal token expiry, and per-role read-only locks (`󰌾`).
- **Full S3 Explorer & CRUD**: Lazy bucket/prefix expansion with pagination, context-scoped tree search, metadata popup (`K`), read-only preview (`l` / `<CR>` / `p`), live `s3://` buffer editing (`e` + `:w`), inline tree rename (`n`) with live overwrite warnings, zero-flicker Move/Copy (`m` / `c`), and docked `Snacks.explorer` Upload/Download (`u` / `d`).
- **Local AWS Emulation with Floci**: Built-in Docker Compose + seed script for repeatable offline testing.

---

## Requirements

- Neovim **>= 0.10** (for async `vim.system`)
- **AWS CLI v2** (`aws` in `PATH`, or `~/.local/bin/aws`)
- [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim)
- A Nerd Font (optional: `nvim-web-devicons` for per-extension file icons)

Run `:AwsExplorer health` (or `:checkhealth aws-explorer`) to verify your environment.

---

## Installation (`lazy.nvim`)

```lua
{
  'george-tk/aws-explorer.nvim',
  branch = 'dev',
  dependencies = { 'folke/snacks.nvim' },
  cmd = { 'AwsExplorer' },
  keys = {
    { '<leader>A', '<cmd>AwsExplorer toggle<cr>', desc = 'Toggle AWS Explorer' },
  },
  opts = {
    sso = {
      auto_login = true,         -- auto-run `aws sso login` in floating terminal when expired
      default_region = 'eu-west-2',
    },
    ui = {
      drawer = {
        position = 'right',      -- 'left' | 'right'
        width = 38,
      },
    },
    s3 = {
      page_size = 100,
      max_edit_bytes = 5 * 1024 * 1024,
    },
    -- Optional local emulator preset (Floci / LocalStack)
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
  },
}
```

---

## AWS SSO Setup (Portal -> Accounts -> Roles)

1. Open the explorer (`<leader>A`) and press **`P`** to open the in-place **Accounts & Roles** view.
2. Select **`Add SSO Portal...`** (or press **`a`**) and enter:
   - **Session Name** (e.g. `work`)
   - **SSO Start URL** (`https://<your-org>.awsapps.com/start#/`)
   - **SSO Region** (e.g. `eu-west-2`)
3. Authenticate once in the browser popup (`aws sso login --sso-session <name>`).
4. Expand your portal with **`l`** to list all Accounts, expand an Account with **`l`** to list its IAM Roles, and press **`l`** on any Role to connect immediately via temporary STS credentials (`aws sso get-role-credentials`).

Your selected `(portal, account, role)` metadata (never secret keys) is saved in `stdpath('state')/aws-explorer-state.json` so you stay connected across Neovim restarts.

---

## Keymaps

### Main Explorer
| Key | Context | Action |
|---|---|---|
| `l` / `<M-l>` / `<CR>` / `o` | Service / Bucket / Folder | Expand or collapse node |
| `l` / `<M-l>` / `<CR>` / `p` | S3 Object | Read-only preview in editor window |
| `h` / `<M-h>` | Any node | Collapse node, or jump to parent |
| `e` | S3 Object | Open in editable `s3://` buffer (`:w` uploads) |
| `n` | Object / Folder | Rename inline in tree (live overwrite warning) |
| `K` | Bucket / Object | Floating metadata popup |
| `a` | S3 root / Bucket / Folder | Create bucket or folder inline |
| `A` | Bucket / Folder | Create new file inline & open in `s3://` buffer |
| `u` | Bucket / Folder | Upload local file or open folder (`Snacks.explorer`) |
| `d` | Object / Folder / Bucket | Download to local folder (`Snacks.explorer`) |
| `D` | Object / Folder / Bucket | Delete (with confirmation) |
| `m` / `c` | Object / Folder | Move or Copy (in-place pick mode) |
| `y` / `Y` | Bucket / Object | Yank `s3://` URI / Yank ARN |
| `/` / `i` | Explorer | Context-scoped tree search (bottom input) |
| `r` / `R` | Any node | Refresh current node / Refresh all |
| `P` / `G` | Explorer | Accounts & Roles switcher / Switch region |
| `W` / `L` | Explorer | Whoami identity popup / Force SSO login |
| `?` / `q` | Explorer | Help popup / Close explorer |

### Accounts & Roles View (`P`)
| Key | Action |
|---|---|
| `l` / `<M-l>` | Expand portal/account, or activate role / local profile |
| `h` / `<M-h>` | Collapse or jump to parent |
| `K` | Inspect Account, Role, Portal, or Local Profile details |
| `n` | Rename SSO Portal display alias |
| `M` | Toggle read-only lock (`󰌾`) on highlighted role/profile |
| `s` | Toggle account ordering (`A-Z` <-> `Recently Used`) |
| `a` | Add SSO Portal wizard |
| `L` | Force `aws sso login` |
| `/` / `i` | Fuzzy filter portals, accounts, and roles |
| `q` / `<Esc>` | Return to AWS Explorer |

### Transfer Pick Modes (`m`, `c`, `u`, `d`)
- **`l` / `<M-l>`**: Collapsed folder -> expand; already-open folder or file -> **select** (opens inline name box; confirm name with **`<M-l>`**, `<CR>` is disabled to prevent accidental submits).
- **`h` / `<M-h>`**: Collapse or jump to parent.
- **`a`**: Create new folder inline.
- **`q` / `<Esc>`**: Cancel.

---

## Commands

- `:AwsExplorer [toggle|open|close]` — toggle/open/close the sidebar
- `:AwsExplorer profile [name]` — open Accounts & Roles view (or switch directly)
- `:AwsExplorer region [region]` — switch AWS region
- `:AwsExplorer login` — force `aws sso login`
- `:AwsExplorer whoami` — show active Account, Role, ARN, and token/cred expiry
- `:AwsExplorer sso add` — launch Add SSO Portal wizard
- `:AwsExplorer health` — run `:checkhealth aws-explorer`

---

## Local Development & Testing (Floci)

```bash
# Start local Floci AWS emulator on http://localhost:4566
docker compose up -d

# Seed sample S3 buckets and objects
./scripts/seed-floci.sh

# Run headless unit & Floci integration test suite
nvim --headless -u tests/minimal_init.lua -l tests/run.lua
```
