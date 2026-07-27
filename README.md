# Hacker Net

Hacker Net is a server-wide clicker game for CC:Tweaked in All The Mods 10. One computer owned by the host is the only authority for balances, clicks, upgrades, passive core production, leaderboards, and saved data. Player computers are interactive terminals; they never calculate or store spendable progress locally.

The visual direction is inspired by neon terminal and light-cycle interfaces such as LDDestroier's TRON program, while Hacker Net's code, economy, screens, and host-authoritative clicker mechanics are original.

## v0.5.0 administration, transfers, and access security

- Upgraded saved host data from schema 2 to schema 3 without changing existing balances, cores, upgrades, or permanent Hacker Net account IDs
- Rebuilt the Players page as a searchable touchscreen account editor
- Added safe host controls for display names, current/lifetime Data, every core count, every upgrade level, and full progress resets
- Added active, suspended, and banned account states with saved reasons and confirmation screens
- Added host-side session revocation and old-computer revocation
- Added persistent purchase history, transfer history, and a permanent host admin audit log
- Added new-terminal approval as the default access policy
- Added one-use `JOIN-########` invite codes with ten-minute expiration
- Added one-use `MOVE-########` player transfer codes with ten-minute expiration and a transfer cooldown
- Added automatic host approval for high-value or repeatedly transferred accounts
- Added admin recovery transfers when the old computer is lost or destroyed
- Made successful transfers revoke and log out the old computer, rotate terminal credentials, and prevent either computer from creating a duplicate profile
- Added per-terminal authorization proofs, host-issued sessions derived from the saved host secret, and a visible host fingerprint
- Added verified trusted-host replacement: a host restored from the same backup can move to a new CC:Tweaked computer ID without clients trusting an unrelated `htp` host
- Added a Security page for join requests, transfer approvals, invite generation, denied terminals, the join policy, and the host fingerprint

## v0.4.0 HTP control and progression

- Made `htp` the automatic network name for fresh hosts and clients
- Automatically migrates the old default `hacker-net` name to `htp` while preserving custom names
- Rebuilt the host computer as a touchscreen control center with Overview, Players, Storage, Displays, and System pages
- Added read-only account identity, balance, status, backup health, display assignment, runtime, and activity views
- Added confirmations for pause/resume, update, and safe shutdown
- Added live monitor role, scale, and primary-monitor controls on the host
- Rebuilt the client computer as a clickable companion dashboard when the main game is on a monitor
- Added companion, full-game, profile, and network terminal modes
- Expanded progression from two to six host-authoritative upgrades:
  - Click Payload
  - Critical Exploit
  - Exploit Chain
  - Core Overclock
  - Cooling Array
  - Fabrication Optimizer
- Added Active, Core, and Utility upgrade categories with current effects, next effects, levels, caps, unlocks, costs, and affordability states
- Rebuilt the Core Market and Power screens with responsive framed cards, inset purchase controls, separated navigation tabs, and balanced sparse-page layouts
- Docked purchase success and error details in a dedicated status panel so feedback never covers another core or upgrade
- Added persistent critical-hit, exploit-chain, and upgrade data to existing accounts without changing existing balances or cores
- Capped Critical Exploit at 20% for a 4x payload, Exploit Chain at a 16-hack interval, and Fabrication Optimizer at a 30% core discount

## v0.3.0 display overhaul

- Redesigned the client, shop, upgrade, profile, leaderboard, network, and host screens
- Added the current Data balance to shop and upgrade screens
- Added green affordable, red unaffordable, and gray locked/offline purchase controls
- Added full-width timed purchase success and error banners that routine syncing cannot replace
- Added exact Buy 1, Buy 10, and Buy Max affordability quotes
- Made a single connected monitor automatically become the main interactive display
- Made an adjacent/touching monitor the automatic main-screen choice when several monitors are detected
- Preserved manual primary-monitor and per-monitor role selections
- Added automatic per-monitor text fitting with a manual scale override
- Added live monitor attach, detach, and resize recovery
- Reduced batched click confirmations to one full snapshot per player per host tick
- Changed connected-client heartbeats to sync without constantly rotating the secure session

## v0.2.3 hotfix

- Fixed the host and client Update buttons failing when the updater library could not access the shell API
- Added an updater regression test that runs without a global `shell`

## v0.2.2 hotfix

- Corrected the Network button layout so its labels sit on a true middle row
- Made connected monitors the default game display instead of mirroring onto the computer
- Added a compact client status screen with computer, host, and monitor information
- Kept the computer terminal as an automatic full-game fallback when no active monitor is available

## v0.2.1 hotfix

- Fixed fresh installs failing when Lua passed `string.gsub`'s replacement count into `fs.combine`
- Added an installer path self-test that runs before any files are downloaded or replaced

## v0.2 features

- Server-wide accounts connected through Rednet
- Safe default client install; host mode must be deliberately requested
- Host discovery with permanent host computer-ID pinning
- Host-issued session tokens for client requests
- Permanent account IDs such as `HN-000042`
- Click-to-generate Data
- Six Active, Core, and Utility upgrade paths
- Seven passive core tiers:
  - Script
  - Copper
  - Redstone
  - Diamond
  - Allthemodium
  - Vibranium
  - Unobtainium
- Lifetime ranks and a global leaderboard
- Responsive Advanced Monitor and terminal UI
- Any number of configurable monitors
- Per-monitor roles: main, mirror, cores, leaderboard, stats, status, host, or off
- In-game Update buttons for host and clients
- Rate limiting and server-side price validation
- Batched click saves, atomic primary saves, and request deduplication
- Buy 1, Buy 10, and Buy Max core controls
- Loading, connection, host-offline, and System Info screens
- Optional mirrored floppy backups across multiple Disk Drives
- No client-side or offline production

## The offline/save rule

The host is authoritative:

1. A click or purchase is applied on the host.
2. The host atomically saves the result.
3. Only after the save succeeds does the host confirm the new balance to the client.

If the primary save fails, Hacker Net rolls the change back and pauses. Clients never increase their displayed balance on their own.

Core production is credited in fixed host ticks. Hacker Net does **not** compare the current time to the last saved time, so shutting down or unloading the host produces no catch-up income when it returns. When the host is offline, every client switches to an offline screen and its click button is disabled.

If another player keeps the host's chunk loaded, the host is still running. Do not chunk-load the host computer if you want production to stop whenever your base unloads.

## Required equipment

### Host

- 1 Advanced Computer
- 1 Ender Modem recommended
- Optional Advanced Monitors
- Optional Disk Drive(s) with floppy disks for backups

### Each player

- 1 Advanced Computer
- 1 Ender Modem recommended
- Optional Advanced Monitor(s)

An Ender Modem is recommended because a normal Wireless Modem is range-limited. Every device must have a modem available to Rednet.

## Installation

CC:Tweaked HTTP must allow `raw.githubusercontent.com`.

On the host computer:

```text
wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua host
```

On every player computer (no argument needed):

```text
wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua
```

The installer opens a setup wizard and creates `/startup/hacker_net.lua`, so the selected role starts again after a reboot. Existing configuration and host data are preserved during updates.

## Host setup

1. Attach and activate an Ender Modem.
2. Attach any monitors you want to use.
3. Optionally connect one or more Disk Drives through the same wired peripheral network.
4. Insert blank floppies when the wizard asks to label them.
5. Install Hacker Net as `host`.
6. Hacker Net automatically opens the HTP network as `htp`.

Backup floppies use this exact label:

```text
HACKER_NET_BACKUP
```

The host detects every connected Disk Drive and mirrors the same latest state to every inserted floppy with that label. The drives do not need custom names, and floppy colors do not change their behavior. Three colored floppies therefore provide three redundant recovery copies. Normal gameplay saves are batched, while floppy mirrors run periodically and during important actions.

The main data file remains on the host at:

```text
/hacker_net/data/state.db
```

### Host controls and pages

The host computer provides six touchscreen pages:

- Overview: health, uptime, players, balances, generation, saves, backups, and safe controls
- Players: searchable account list plus summary, core, upgrade, access, reset, rename, and recovery-transfer controls
- Security: join approvals, high-value transfer approvals, one-use invites, denied terminals, join policy, and host fingerprint
- Storage: internal save status and each connected backup floppy's disk ID, save number, and health
- Displays: live monitor role, scale, and main-monitor controls
- System: host/session details, queued requests, last-save state, and the saved admin audit

- `P`: open pause/resume confirmation
- `S`: force a save and floppy mirror
- `U`: open update confirmation
- `Q`: open safe-shutdown confirmation

Connected leaderboard and status monitors are read-only. The monitor assigned `host` and the host computer provide the private interactive control center.

## Client setup

1. Attach and activate an Ender Modem.
2. Attach any Advanced Monitors.
3. Install Hacker Net as `client`.
4. Enter a display name.
5. Enter a one-use `JOIN-########` or `MOVE-########` code if the host gave you one; otherwise leave it blank and wait for host approval.
6. Hacker Net automatically looks for the HTP network.
7. Confirm the main monitor and assign any extra monitor roles. Automatic sizing is enabled by default.

With one connected monitor, Hacker Net automatically uses it as `main`. With several monitors, an adjacent monitor named for a computer side such as `left` or `top` is preferred; otherwise the saved primary monitor or first wired monitor is used. Extra monitors can continuously show cores, the leaderboard, personal stats, network status, or a mirror of the interactive UI. Hacker Net fits text to each display automatically unless a manual scale is selected. While a monitor is active, the computer defaults to the companion dashboard; use its Mode control or press `T` to switch views. If every monitor is disconnected or turned off, the computer automatically becomes the full game screen. Rerun `/hacker_net/configure.lua client` or press `M` to change the layout later.

### Client controls

- Mouse/monitor touch: press UI buttons
- `Space` or `Enter`: execute a click
- `1`–`5`: Hack, Cores, Power, Rank, Network
- `R`: rediscover/reconnect to the host
- `M`: configure monitors
- `T`: cycle the computer between companion, full-game, profile, and network modes
- `U`: update
- `Q`: close the client

### Account transfers

If the old computer still works:

1. Open the Network page on the old client.
2. Press **Transfer** and copy the displayed `MOVE-########` code.
3. Install Hacker Net on the new computer and enter that code during client setup.
4. High-value or frequently moved accounts wait on the host Security page for approval.
5. After a successful move, the old computer is immediately revoked and cannot create a replacement profile.

Transfer codes work once, expire after ten minutes, and never contain balances, cores, or upgrade data. Progress remains on the host. If the original computer is unavailable, select the account on the host Players page and use **Admin Move** with the new CC:Tweaked computer ID.

## Updates

Press the Update button on either the host or a client, or rerun the matching install command. Updates stage every runtime file before replacing the installed version. Configuration and saved game data are not part of the replacement set.

## Save recovery

At startup, the host tries these sources in order:

1. Internal primary state
2. Internal `.bak` state
3. The newest valid `HACKER_NET_BACKUP` floppy

If the host computer is replaced, install Hacker Net on the new computer, connect a labeled backup floppy, and start the host. Schema 3 backups preserve the HTP host identity, accounts, authorization data, audit history, and transfers. Updated clients verify the restored fingerprint and per-account proof before accepting the new host computer ID.

## Security note

Hacker Net validates all prices, earnings, transfers, and mutations on the host and rate-limits click requests. Clients never submit balances or profile files. v0.5 adds keyed integrity checks and terminal credentials, but CC:Tweaked Rednet is not encrypted or cryptographically secure. Hacker Net is designed for a normal community server, not a hostile network where players can inspect and forge raw modem traffic.

## Project status

v0.5 is the administration, secure-transfer, and terminal-access release. Prestige/Reboot progression, achievements and rewards, daily/weekly leaderboards, HTP-wide events, global goals, core specializations, per-core firmware, and advanced backup restore tools remain planned for later releases.
