<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/hero-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="media/hero-light.png">
    <img src="media/hero-dark.png" alt="Headroom: Will this week's allowance last? The Headroom popover open under its menu bar meters.">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/ScaleXY/headroom/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/ScaleXY/headroom?label=latest&color=4A8EFF"></a>
  <img alt="For macOS 15 and later" src="https://img.shields.io/badge/macOS-15%2B-1C1C1E">
  <img alt="Free and open" src="https://img.shields.io/badge/license-public%20domain-30D158">
</p>

<p align="center">
  Headroom sits in your menu bar and answers one question for your Claude, Codex and Google AI plans:<br>
  <b>do you have room to spare this week, are you on track, or should you slow down?</b>
</p>

<br>

## Install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/ScaleXY/headroom/main/install.sh | bash
```

Headroom appears in your menu bar a few seconds later and opens a short welcome to set it up.

Or install it with [Homebrew](https://brew.sh), which also links the `headroom` command and its man page:

```sh
brew install --cask scalexy/tap/ai-headroom
```

Prefer a disk image? Every [release](https://github.com/ScaleXY/headroom/releases) has a DMG; open it and drag Headroom to Applications.

You'll need a Mac with Apple silicon on macOS 15 or later, and Claude Code, Codex or Antigravity signed in to your subscription.

<br>

## Set up your way

<img src="media/welcome.png" alt="The welcome window: what the colors mean, picking Claude Code and Codex, shaping the menu bar with a live preview, and tuning the 5-hour warning">

A five-step welcome lets you choose which tools to watch, what the menu bar shows, when the 5-hour session should warn you, and which notifications you want. Every choice previews live and applies at once, and it's all in Settings later.

## Your week, at a glance

<img src="media/menubar.png" alt="Headroom's menu bar meters on dark, light and busy wallpapers">

Each provider gets five cells in your menu bar. **Blue** means you have room to spare, **white** means you're on track, **amber** and **rose** mean slow down. An hourglass shows when unused allowance is about to renew, and a countdown appears when your 5-hour session is nearly used up.

## Make it yours

<img src="media/customize.png" alt="Menu bar variations: default, with percentages, the meter tracking the 5-hour session, whichever is tighter, and most urgent only">

Add the percentage beside each meter, keep the 5-hour timer always visible, show only the most urgent provider, or let the cells track the 5-hour session instead of the week (marked with a small **5H**). **Whichever is tighter** switches over only while the session is the closer limit. Light, dark or system appearance, your call.

## Settings, with a live preview

<img src="media/settings.png" alt="Settings: the Limits card section with meter and graph toggles beside a live card, and the 5-hour session section with the warning level and a sample alert">

Settings looks and works like the welcome window. Each section shows a live preview of what it changes, so you see the card, menu bar or alert before you leave. Turn the meter and the graph on or off for the week and for the 5-hour session, set prices for your plan, and install the `headroom` command.

## Not just a percentage

<img src="media/pace.png" alt="The four states of the Limits card: Plenty available, On track, Getting tight, Very tight">

82% left sounds great until you notice it renews tomorrow. The **Limits** tab fills one level, the Reservoir, to what's left this week, with when it renews beside it. Headroom compares what's left with the time left, draws your week so far, and tells you in one sentence whether to use more, keep going, or ease off, and roughly when you'd run out.

## First-class 5-hour limits

<img src="media/session.png" alt="The Limits card with each 5-hour session under the week: sessions so far, a heads-up that this one runs out before the reset, the amber warning, and paused until reset">

The 5-hour session is usually the limit you hit first. Under the week's graph, on the same time axis, each session is a bar as tall as you used it: amber from your warning level (75% by default, or 50, 60 or 90%), rose with a × when it hit the limit. The running one shows where it's heading, and a note says when it will run out before the reset: *runs out around 10:54 AM at this rate, 1h 17m before the reset*. Past the warning level a banner counts down to the reset, and at the limit Headroom tells you exactly when you're back, and how much of the week is still waiting. Plans without a 5-hour limit see each day's share of the week instead.

<img src="media/sessions.png" alt="Each 5-hour session's peak in the Limits chart, and Past weeks counting the sessions that hit the limit">

A run of near-misses stands out, and Past weeks count the sessions that hit the limit. Optional notifications tell you when a session is nearly used, when you hit the limit, and the moment it's back.

## Caps, early resets and expiring credits

<img src="media/callouts.png" alt="Callouts for a model cap reached, a model cap running low, an early reset, and reset credits about to expire">

If a single model like Fable has its own weekly cap, Headroom tells you when that cap is the one to watch. It also notices when your week resets early, and highlights reset credits that are about to expire so you don't lose them.

## Google AI plans

Headroom reads Google AI Plus, Pro and Ultra through the Antigravity CLI (`agy`), the same way it reads Claude Code and Codex: the week and the 5-hour session for Gemini models, and the Claude and GPT models' pool as its own cap once you use it. Antigravity doesn't say which plan you're on, so pick yours in **Settings → Advanced** for the plan pill. It keeps no token logs Headroom can price, so Gemini has limits and Past weeks but no Activity.

## A plain answer when something's off

<img src="media/faults.png" alt="Messages for offline, signed out, format changed, service outage, enterprise plan, and CLI not found">

Offline, signed out, a service outage: Headroom says what happened and how to fix it, keeps showing your last reading with its age, and tries again on its own.

## What your usage is worth

<img src="media/activity.png" alt="The Activity tab with hourly token bars and cost, and Past weeks">

The Activity tab opens with what your usage is worth at API prices across Claude and Codex, then shows your tokens hour by hour for the last day, week or month. Turn **Include cached reads** off to see only fresh tokens. Drag across the bars to price any stretch of time, and break it down by model or project. **Past weeks** shows how much of each week you used, which weeks ran out early, and how much renewed unused.

## Share your burn

<img src="media/share.png" alt="Share card, two-provider snapshot, and a text version">

Right-click any card to copy a share image or a text version. Shares never include project names or your history.

## Follow long agent runs

<img src="media/runs.png" alt="The Runs tab: a question leading the list, a run whose turn ended, the day's receipt with nothing running, and the light appearance">

Connect your agents in **Settings → Runs** and every Claude Code and Codex run shows up in the **Runs** tab. The one that needs you most is opened at the top: a question with who asks, or, when an agent has ended its turn, what's left for you (including work only you can do). Then come the runs at work, then the ones that settled today and yesterday, each day with one total of runs, time worked and cost. With nothing running, the top card is the day's receipt. Each run is titled by what it's doing: the title the agent declared, else the one Claude Code or Codex gave the session. Underneath sits where it runs: the GitHub repo (or project folder), the branch, and for another Mac's run, that Mac. If the agent declared a plan, you get a percentage and an estimate of the time left. If it didn't, you see how many of the agents it spawned have finished, since nobody knows how many more are coming. When a session ends with work open, its run settles as "Left at 95%" with a receipt; resume the session to pick it up, or close it.

<img src="media/run-page.png" alt="A run's own page as a Briefing, with its percentage, tasks and open work, and as Lanes, a timeline with now, the 5-hour limit's pause and the finish">

Click a run to open its own page: what it's working on, how far along it is, its open tasks under their parents, and when it should be done. Read it as a **Briefing**, or as **Lanes**: a timeline of each task with now, the limit's pause and the finish on one axis.

<img src="media/run-states.png" alt="Run pages for an agent asking a question, a run paused at the 5-hour limit, a run without a plan counting finished agents, and a finished run with its time, tokens and cost">

When an agent stops to ask you something, the run moves to the top with the question and the answers it offered, and one click opens the session to answer it. Headroom forecasts when a run will pause at your 5-hour limit, when it resumes and when it should finish. A finished run shows what it took: how long it worked, how many tokens, what it cost, and where the time went.

<img src="media/runs-menubar.png" alt="The menu bar with a run beside the meters: a percentage, an agent count, several runs, one or two that need you, and one gone quiet">

More than one Mac? With **Settings → iPhone & Watch** sync on, the Runs tab also lists the runs on your other Macs, in the same list as this Mac's: what needs you first, then what's live, then what finished in the last day. A run from another Mac carries a small computer mark and names its Mac underneath (it's titled by what ran it, “Claude Code run”, when that Mac keeps task names to itself), opens to the same page, and is read-only here, since its session lives on the Mac it runs on; a Mac that has gone quiet says when it was last seen. You see what that Mac chose to sync: state and progress, plus titles and the question being asked if it includes them. Turn it off in **Settings → Runs → Layout**. The menu bar, notifications and widgets stay about this Mac's own runs.

While a run is live, its progress sits beside the meters in the menu bar, with a rose mark when one needs you (turn this off in **Settings → Menu Bar**). With a single run asking, clicking the menu bar icon takes you straight to it. Pick which runs notify you in **Settings → Runs**.

Run `headroom hooks install` to hear about permission prompts the moment they happen, and `headroom task guide` to show agents how to declare a plan, so the percentage reflects the real plan rather than a guess. `headroom tasks` shows the same runs in your terminal.

## Keep your Mac awake

Right-click the menu bar item and choose **Keep Awake** to keep a long run going. It uses macOS's `caffeinate` and offers every mode it has: prevent display, idle, disk or system sleep, or declare the user active. Run it for 15 minutes up to 8 hours, until your 5-hour session resets, or until you turn it off. It stops when you quit Headroom and picks up again at the next launch for whatever time is left.

## Cool it harder

macOS lets the chip get hot before the fans really spin up, which slows long AI runs down. Right-click the menu bar item and choose **Fan Control** to set your own curve with two numbers. At the **min temperature** the fans run at their lowest speed. At the **max temperature** they run at full speed. Between the two, speed rises in a straight line. Below the min temperature, macOS runs the fans as usual. Under **Sensor**, pick the temperature the curve follows: the average of the CPU and GPU cores (the default), the CPU or GPU alone, or the single hottest core. While it runs, the menu bar shows that temperature and the fan speed beside the meters (turn this off in **Settings → Menu Bar**).

Fan speeds can only be set as root, so Headroom ships a small helper for it. The first time you turn Fan Control on, macOS asks you to allow Headroom under **Allow in the Background** in **System Settings → General → Login Items & Extensions**. The helper gives the fans back to macOS as soon as you turn Fan Control off or Headroom quits or crashes. Like Keep Awake, it comes back on at the next launch. Quit other fan apps such as Macs Fan Control first, or they'll fight over the fans.

## On your iPhone, iPad and Apple Watch

Turn on **Settings → iPhone & Watch** and Headroom on iPhone, iPad and Apple Watch shows the same Limits card, Reservoir, Burn-o-meter and Activity, with Home Screen widgets, Lock Screen and watch-face complications, and a Live Activity that counts down your 5-hour session. Several Macs, or several Claude and Codex accounts? Each account is one card, however many Macs report it, and its activity adds up across them.

Long agent runs come along too, with the same states and run pages: Now shows each Mac's live runs (percent done or agent counts, and what needs you), the watch lists them, a Live Activity follows the most pressing one, and the phone can tell you when a run needs your input, an agent finishes a long turn, or a run finishes. Only state and progress sync unless you turn on **Include task names**, which adds run and task titles.

## Also in your terminal

<img src="media/terminal.png" alt="The headroom command showing the weekly summary, a one-line status, and waiting for the session to reset">

Type `headroom` for the same summary, including where your 5-hour session is heading, add a one-line status to your prompt or editor, or have a long job wait until your session frees up. `man headroom` has the details.

<br>

## Private by design

- Headroom only **reads** your usage. It never sends a prompt, never uses one of your reset credits, and never changes your sign-in.
- Nothing runs as root unless you turn on Fan Control, and then only its small fan helper, which accepts requests from Headroom alone.
- Your token counts come from files already on your Mac. Nothing you type is stored.
- Run tracking reads those same transcripts to see which agents were spawned. It keeps only the labels agents and their tools wrote (task titles, agent descriptions and session titles), agent types, model names, the project folder's name and its git repository and branch (read from the folder's git settings), all on your Mac in `~/Library/Application Support/Headroom`. With iPhone & Watch sync on, only each run's state and progress go to your iCloud, plus titles if you turn on **Include task names**; your other Macs read the same records, nothing more. Turn tracking off in **Settings → Runs**.
- **Nothing leaves your Apple Account, even when you sync.** Turn on iPhone & Watch sync and your readings, history, token counts, account emails and the state and progress of your agent runs travel through your own private iCloud to devices signed in to the same Apple Account, end-to-end encrypted. There's no Headroom server and no sign-up, so we never see any of it. Prompts, project names, file paths and sign-in details never sync. Run and task titles sync only if you turn on **Include task names**; the notes agents write and their failure reasons never do.
- Headroom connects only to Anthropic's usage page, your iCloud when sync is on and, if you leave it on, the Claude and OpenAI status pages. No analytics, ever. Notifications are local.
- It's light: about 17 MB of memory and no CPU while it waits.

## Update or remove

Run the install command again to update, or `brew upgrade --cask ai-headroom` if you used Homebrew. To remove Headroom:

```sh
curl -fsSL https://raw.githubusercontent.com/ScaleXY/headroom/main/install.sh | bash -s -- --uninstall
```

With Homebrew, run `brew uninstall --cask ai-headroom`; add `--zap` to remove your history and settings too.

## License

Public domain under [The Unlicense](LICENSE). Use it, change it, sell it; no permission needed.

<br>

<p align="center"><sub>Claude is a trademark of Anthropic. OpenAI and Codex are trademarks of OpenAI. Headroom is an independent project and isn't affiliated with either.</sub></p>
