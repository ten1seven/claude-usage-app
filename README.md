# Claude Usage

**[Download the latest release](https://github.com/ten1seven/claude-usage-app/releases/latest/download/ClaudeUsage.zip)** · [Website](https://ten1seven.github.io/claude-usage-app/)

An unofficial macOS menu bar app for keeping tabs on your Claude plan's usage limits, built the same way as GitHub Status, Vercel Status and Meili Status.

- **Clawd in the menu bar**: the Claude Code character, drawn from the CLI's own pixel art at its true proportions (the CLI's pixels are twice as tall as wide, so each of its rows becomes two square rows). His body fills left to right with the session limit (or the weekly limit, or whichever is higher), and his pose follows the state: calm and blinking now and then, happy for the first 15 minutes of a fresh window, typing while any Claude Code session is working (with a sweat drop past 90%), arms up past 60%, wide-eyed and sweating past 90%, asleep when a limit is used up, looking at a "!" during a Claude incident, dizzy when a refresh fails, and faded when signed out. White by default (black on a light menu bar), or Claude orange or status colors. An optional percentage sits beside him. Every state is in [docs/menubar-states.png](docs/menubar-states.png).
- **Ohm on the desktop** (off by default, in Settings): a little pixel-art pocket radio that floats above your windows and follows your sessions. While one works, its antenna blinks, its grille lights a bar per session (up to four), and its screen shows the kind of step: typing for edits, a scanning beam for reading, a prompt and level bars for anything else. It brings in a tiny radio per subagent (up to four), waves with a "?" on screen when a session asks a question or wants a plan approved, celebrates when a turn of 20 seconds or more ends, shows a flat battery when a limit is used up, and sleeps after 10 quiet minutes. It needs no care. Drag it anywhere, click it to open the session that's asking or just finished (Desktop sessions), right-click to preview moods or hide it. Its walks stay on the display you put it on; to keep it to one part of a display, set a zone (Settings, or right-click Ohm, then drag a box) and clear it the same way. It stays still with Reduce Motion on. `ClaudeUsage --pet` runs Ohm alone; `--pet-snapshot <dir>` renders every mood.
- **Session**: percent used, when the 5-hour window resets, a tick for how far through the window you are, and where it's heading: "On pace for about 70% by the reset" or "On pace to run out 3:40 PM, 1 hr before it resets".
- **Weekly limits**: the all-models weekly limit and any model-specific ones (such as Fable), each with its reset and pace tick; this week's split by surface (Claude Code, Chats, Cowork); and extra usage spend when it's on.
- **Active sessions**: every Claude Code session running on this Mac (Desktop, terminal, SDK or IDE), working or idle and for how long, with its project, model, cost since it started, and any subagents still running, plus a line saying what it's doing: for a working session, the step it's on ("Package, reinstall and relaunch", "Editing Clawd.swift", "Waiting on an agent: …") or its task-list step; for an idle one, what you last asked it. Hover for the full prompt and plan step. Checked every 10 seconds; the activity line can be turned off in Settings, since it shows your prompts. Click a Desktop session to open it in Claude (`claude://code/continue?session=local_…`, the link the desktop app's own Spotlight and Dock entries use); hover for a ⋯ menu (or right-click) with Show Folder in Finder, Copy Session ID, for a terminal session Continue a Copy in Claude (`claude://resume`, which imports the conversation and leaves the terminal running), and End Session…, which asks first, then quits the process (SIGTERM, then SIGKILL after 5 seconds). The conversation stays on disk; a terminal session resumes with `claude --resume <id>`.
- **History**: every refresh that changes something is saved (90 days kept), and charted as the last 24 hours of the session limit or four weeks of the weekly limit, with resets marked.
- **Claude Code on this Mac**: today, 7 and 30 days of activity from Claude Code's own logs, a cost-per-day chart, and the top models and projects, priced at API list rates as a sense of scale (your plan isn't billed this way).
- **Footprint**: a rough estimate of the electricity and cooling water behind those tokens for today, 7 or 30 days ("≈ 630 Wh, ≈ 0.7 L"), with everyday comparisons sized to the amount: running an average home for 31 minutes, charging a phone 42 times, 3 glasses of water. See [How the footprint is estimated](#how-the-footprint-is-estimated); Settings explains the caveats and can hide the panel.
- **Messages**: open incidents and maintenance from status.claude.com, a lapsed or soon-to-end Claude Code sign-in, limits at 90% or more, and limits on pace to run out.

- **Updates**: Sparkle checks the appcast on the website once a day and installs updates signed with the project's key. A banner in the menu says when one is waiting; Settings has Check for Updates… and the daily-check toggle.

SwiftUI `MenuBarExtra`, macOS 14+, universal (Apple silicon and Intel). The only dependency is [Sparkle](https://sparkle-project.org) for updates.

Not made by, endorsed by or affiliated with Anthropic. Needs Claude Code signed in with a Claude plan.

## Install

Download `ClaudeUsage.zip` from the [latest release](https://github.com/ten1seven/claude-usage-app/releases/latest), unzip it, drag Claude Usage to Applications and open it. It's signed with a Developer ID and notarized by Apple.

## Build and run

```bash
xcodegen generate
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Release -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/ClaudeUsage.app
```

`scripts/package.sh` builds a Release copy into `dist/` and zips it, signed with the Apple Development certificate, for local installs. Debug builds and copies run from DerivedData never update themselves.

## Releasing

`scripts/release.sh 1.0.1` bumps the version in `project.yml` (and commits it), builds a universal Release, signs it with Developer ID and hardened runtime (Sparkle's helpers inside out, then the app), notarizes and staples it, checks it with Gatekeeper, and signs the zip for Sparkle. It stops first if the working tree is dirty, if you're not on `main`, or if GitHub's `main` has commits this checkout doesn't (another checkout may have released, and its build number would be reused). It needs the Developer ID certificate, the `notarytool-profile` notary credential and the Sparkle key (keychain account `claude-usage`) on this Mac. `--dry-run` builds and signs the current version without notarizing or committing.

Then add an `<item>` to `docs/appcast.xml` with the printed `edSignature` and `length`, tag the version, upload `build/release/ClaudeUsage.zip` to a GitHub release with that tag, and push `main`, in that order so the appcast never points at a missing zip. The website (`docs/`, on GitHub Pages) reads the newest version from the appcast. `swift scripts/render-og.swift` re-renders its social preview image.

The Sparkle private key lives only in this Mac's login keychain. Back it up (`generate_keys --account claude-usage -x key.txt`, from `build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin`) and keep it somewhere safe: without it, installed copies can't be updated.

## Sign-in

There's nothing to set up if you use the Claude Code CLI: the app reads the claude.ai sign-in the CLI keeps in the login Keychain (generic password, service `Claude Code-credentials`) and calls the same endpoint Claude Code's `/usage` command does.

- It reads the item through `/usr/bin/security`, which is already on the item's access list because Claude Code writes it that way, so macOS doesn't ask for permission every time the CLI renews its token.
- The app never writes the credential. Access tokens last about 8 hours and the CLI renews them only when it makes a request, so the token goes stale on days you use Claude Code through the desktop app or not at all. When that happens (and **Renew the token automatically** is on, the default), the app has the CLI renew it by running once:

  ```bash
  claude -p "Reply with ok." --model haiku --tools "" --strict-mcp-config --system-prompt "Reply with ok." --setting-sources "" --no-session-persistence
  ```

  That's about 850 tokens of Haiku, at most once every 15 minutes, and the CLI saves the new token itself. **Renew Now** in the menu or Settings does the same on demand.
- The sign-in itself ends every so often (the CLI warns a few days ahead). The app shows a message five days out; run `claude auth login` to start a new one.
- The `claude` command is found in the usual install locations (`~/.claude/local`, `~/.local/bin`, Homebrew, nvm), or through your login shell. Set its path in Settings if it lives somewhere else.

## Notifications

With **Notify about usage** on (the default), each refresh checks every limit (session, weekly, and model-specific weekly) and sends a macOS notification when one:

1. crosses an alert level (75%, 90% and 100% by default; 50%, 80% and 95% are also available),
2. is on pace to run out before it resets (from 25% used, once there's enough of the window to judge), or
3. resets after being at least half used (off by default).

Each fires once per window. There's also an alert for new status.claude.com incidents. **Send Test Notification** checks that macOS lets them through.

## How pace works

For each limit, the window started at `resets_at` minus its length (5 hours or 7 days). The rate is how much it filled over the last hour (session) or day (weekly), from saved history, or since the window started when there isn't enough history yet. Nothing is projected until 20 minutes into a session or 12 hours into a week.

## How the footprint is estimated

Anthropic doesn't publish energy per token, so the figures in `Energy.swift` are order-of-magnitude estimates from public numbers for large models on modern GPUs, including data-center overhead: Epoch AI put a typical ~500-token chatbot reply at about 0.3 Wh, and Google measured a median Gemini prompt at 0.24 Wh. That's about 2 J per generated token. Reading input is batched and much cheaper per token, and a cache read skips most of that work, so the ratios follow the API's price ratios:

| Tokens | Joules each (Opus, Fable) |
| --- | --- |
| Output | 2 |
| Input and cache writes | 0.4 |
| Cache reads | 0.04 |

Sonnet counts at half that and Haiku at a fifth. Each comparison fits a range of amounts, and each time the menu opens it picks two at random from those that fit (and one for water). Energy comparisons use an average US home at 1.2 kW (about 10,500 kWh a year), 15 Wh to charge a phone and 60 Wh a laptop, 3.3 miles (5.3 km) per kWh for an electric car and 65 miles (110 km) for an e-bike, 0.1 kWh to boil a full kettle, 0.04 kWh a slice of toast, 1.2 kWh a dishwasher load, 0.5 kWh a load of laundry, a 1,100 W microwave, a 1,500 W hair dryer, a 200 W game console, a 100 W TV, a 30 W laptop in use, a fridge averaging 50 W, a 10 W LED bulb, 105 kcal in a banana and 33.7 kWh in a gallon of gas (8.9 kWh in a liter).

Water is the cooling water data centers evaporate, worked out from the electricity at about 1.1 liters per kWh: Google measured a median Gemini prompt at 0.24 Wh and 0.26 mL ([Google Cloud, August 2025](https://cloud.google.com/blog/products/infrastructure/measuring-the-environmental-impact-of-ai-inference)). That leaves out the water power plants use to make the electricity, which studies that include it, such as UC Riverside's [Making AI Less "Thirsty"](https://arxiv.org/abs/2304.03271), put at roughly 3 to 5 times as much in all. Water comparisons use a 5 mL teaspoon, a 30 mL sip, a 250 mL glass, a 240 mL cup of coffee, a 500 mL bottle, a 1.7 L kettle, about 2 L to wash your hands and 8 L to brush your teeth with the tap running, a 6 L toilet flush, 13 L a dishwasher load, 50 L a load of laundry, a shower at 8 L a minute and a 150 L bathtub.

## Where the data comes from

| Data | Source |
| --- | --- |
| Limits, resets, weekly split, extra usage | `GET https://api.anthropic.com/api/oauth/usage` (Bearer token, `anthropic-beta: oauth-2025-04-20`) |
| Account and plan | `GET https://api.anthropic.com/api/oauth/profile` (hourly) |
| Platform status | `GET https://status.claude.com/api/v2/summary.json` |
| Claude Code activity | `~/.claude/projects/**/*.jsonl` (last 32 days) |
| Active sessions | `~/.claude/sessions/<pid>.json`, plus each session's log (usage, `last-prompt`, tool calls without a result yet, plan updates) and `subagents/*.meta.json` |

**Caveats**

- The OAuth usage endpoint isn't publicly documented. The app uses the generic `limits` array when it's there (it carries model-scoped weekly limits and severities) and falls back to `five_hour` / `seven_day` / `seven_day_opus` / `seven_day_sonnet`. Decoding is lenient so new fields don't break it.
- Claude Code writes one log line per content block of a reply, and resumed sessions copy earlier messages into a new file, so lines are de-duplicated by message id and request id and counted at their earliest timestamp. Parsed entries are cached in `~/Library/Application Support/ClaudeUsage/log-cache.plist` with each file's read offset, so a refresh reads only what was appended. The first scan of a busy month takes about 15 seconds; later ones take well under a second.
- Each running Claude Code process keeps `~/.claude/sessions/<pid>.json` up to date with its name, folder and busy or idle status. That format is internal to Claude Code too, so it's decoded leniently; a file is skipped unless its process is still running and started when the session says it did, so leftover files and reused PIDs don't show up.
- Prices (per million tokens, cache writes at 1.25x input for 5 minutes and 2x for 1 hour) are hard-coded in `LogScanner.swift`. Models with no known price are left out of the cost and noted under the section.

## Debugging

Render the UI with sample data (no network):

```bash
build/DerivedData/Build/Products/Debug/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --snapshot /tmp/claude-usage-snapshots
```

Dump the raw usage and profile responses for your sign-in, with names, emails and ids redacted, to check real field names:

```bash
build/DerivedData/Build/Products/Debug/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump /tmp/claude-usage-dump
```

Render the menu from your real data after the first refresh, printing the model state:

```bash
dist/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --live-snapshot /tmp/claude-usage-live
```

End a running session by PID through the same code path as the menu's End Session (it quits the process, so pick a throwaway one):

```bash
dist/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --end-session <pid>
```

## App icon

The icon is generated, not drawn by hand: `scripts/render-icon.swift` draws the 1024px artwork with CoreGraphics (dark rounded tile with a terracotta glow, Clawd the Claude Code character in pixels on the same 17×10 grid as the menu bar, and a usage bar). To change it, edit the script, then render it and resize it into `ClaudeUsage/Assets.xcassets/AppIcon.appiconset/`:

```bash
swiftc -O -o /tmp/render-icon scripts/render-icon.swift && /tmp/render-icon /tmp/icon-1024.png
for s in 16 32 128 256 512; do sips -z $s $s /tmp/icon-1024.png --out ClaudeUsage/Assets.xcassets/AppIcon.appiconset/icon_${s}x${s}@1x.png; sips -z $((s*2)) $((s*2)) /tmp/icon-1024.png --out ClaudeUsage/Assets.xcassets/AppIcon.appiconset/icon_${s}x${s}@2x.png; done
```
