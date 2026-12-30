# Changelog

## 1.3.28

- Restored compatibility with earlier macOS 27 releases, including 27.2. The same app also works on 27.3 and keeps the Wi-Fi and Spotlight startup fixes.

## 1.3.27

- Enclosure Bar waits for native menu bar switches to load at login. If one switch is unavailable, it still applies the remaining choices, including Spotlight and Wi-Fi.

## 1.3.26

- Drag an icon from the Enclosure Bar row in Settings directly onto the macOS menu bar. Release at the insertion line to place it. Settings stays open and updates both rows.
- Closed apps keep their place in Enclosure Bar when you edit other icons in Settings.

## 1.3.25

- Improved one-slot moves when the menu bar takes a moment to respond after you release a wide icon. Enclosure Bar checks the buttons again only if macOS still reports the menu bar background at the drop.

## 1.3.24

- Fixed a case where a wide icon could snap back on the first drag. Enclosure Bar now remembers where you grabbed it even when macOS reports the floating icon’s position, and checks that both icons changed places.

## 1.3.23

- The insertion line for a wide item like Pacemark now responds as you drag it one slot sideways, even if macOS is slow to show or dismiss the floating icon. Keep Command held until you release over the marked slot.

## 1.3.22

- Fixed a missed first Command-drag when macOS temporarily reports an empty position for a wide item like Pacemark. Enclosure Bar now reads only the display where you started dragging.

## 1.3.21

- Improved sideways Command-drags of wide items like Pacemark, including when you grab them off center. If macOS leaves the item in place, Enclosure Bar can finish a one-slot swap by sliding the smaller app icon across.

## 1.3.20

- Fixed a startup crash when System Settings refreshes its Menu Bar pane during an update. Enclosure Bar also looks up a switch again if macOS replaces it while restoring your saved layout.

## 1.3.19

- Wide menu bar items like Pacemark are easier to move by one slot. Command-drag from the middle by about the width of the neighboring icon and release when the vertical line appears.
- If macOS drops a wide item while you’re still dragging, an underline follows your pointer so you can see where you’re moving it.

## 1.3.18

- Fixed a case where a menu bar icon snapped back during a sideways Command-drag, especially at the left edge. If a line appears, keep dragging and release at the position you want. Enclosure Bar will try to finish the move there.

## 1.3.17

- Command-drag an icon sideways to rearrange the menu bar. Enclosure Bar stays closed until you drag down out of the bar.
- If you drag sideways first and then drop into Enclosure Bar, it remembers the icon you grabbed, even if another icon has moved into its old spot.
- Releasing inside the menu bar keeps the icon there, even along the bottom edge of the bar.

## 1.3.16

- Wi-Fi, Battery, Sound, Bluetooth and Kumo now update while the popout is open, even without Screen Recording. Hover over an icon for details. Kumo’s filled cloud means its core is ready.
- Enclosure Bar no longer brings hidden items back into the menu bar just to take a picture, even when a picture is missing. The old `IconRefresh` setting is ignored.
- Other items keep their last picture or show an app icon. With Screen Recording enabled, Enclosure Bar can refresh the picture when you hide an item or finish using its menu.
- Agents can run `enclosurebar update --check --json` to check for a release and `enclosurebar update --json` to install it. The existing `enclosure-bar` command works too.

## 1.3.15

- Hidden icons are no longer refreshed automatically: every way of doing it showed in the menu bar. An icon's picture is still taken again each time you open it. To turn the automatic refresh back on: `defaults write io.github.kezaer.enclosure-bar IconRefresh popout` (or `periodic`, `idle`).
- Removes 1.3.14's still picture over the menu bar, and repairs the icons it saved, which showed on a black box.

## 1.3.14

- Refreshing hidden icons no longer makes the menu bar jump: Enclosure Bar covers the bar with a still picture of itself while it shows and photographs the hidden icons underneath.

## 1.3.13

- Hidden apps' icons stay up to date in Enclosure Bar, including notification counts and status changes. macOS doesn't draw hidden icons, so about every two minutes Enclosure Bar shows them in the menu bar for a moment, three at a time, to take a new picture. It waits while the pointer is near the menu bar or a mouse button is held. Wi‑Fi, Sound and Kilobat are not included.
- Opening an app from Enclosure Bar always takes a new picture of its icon.
- To try other timing: `defaults write io.github.kezaer.enclosure-bar IconRefresh popout` (when Enclosure Bar opens), `idle` (after 30 seconds without input) or `off`.

## 1.3.12

- Placing an app dragged out of Enclosure Bar waits for you to stop moving the mouse before each of its own drags. Before, its drag and your movement could pull the pointer back and forth until macOS gave up with "macOS couldn’t place … there." It also tries one more time before giving up.
- Dropping a menu bar item into Enclosure Bar is more reliable: Enclosure Bar retries reading which item you pressed, and keeps the drop target open even if another window takes focus during the drag.

## 1.3.11

- Drag an app within Enclosure Bar to change its place there. A line shows where it will go.

## 1.3.10

- Dropping a menu bar item into Enclosure Bar no longer sometimes fails with "Enclosure Bar couldn’t tell which item was dragged." Enclosure Bar now reads which item is under the pointer when you press, including near an item's edge and for apps with several items.

## 1.3.9

- Command-dragging a menu bar item opens Enclosure Bar while Settings is open too. Before, it didn't open while Settings was open. Settings updates its rows after the drop.

## 1.3.8

- Drag an app out of Enclosure Bar onto the menu bar to show it there. A line in the menu bar shows where it will go, and it lands where you drop it.
- Command-drag a menu bar item and Enclosure Bar opens below it. Drop the item into Enclosure Bar to hide it there, in the place you drop it. Items that can't be hidden show why.

## 1.3.7

- Agents: new `click_item` command (`enclosure-bar ctl click_item --bundle-id …` and the MCP tool). Inside a test session it clicks an app's status item once, showing it first if it is hidden or in overflow, and returns the item's frame. It refuses apps with several status items. The agent skill now uses it.

## 1.3.6

- Agents: ending a test session no longer reports Enclosure Bar's own icon as "original slot unavailable" when you have hidden that icon, and `list_items` reports it as hidden rather than visible. During a session the icon still appears as a test tube, then hides again.

## 1.3.5

- Opening a hidden macOS item, such as Wi‑Fi, works while System Settings shows another page. Enclosure Bar switches it to Menu Bar to flip the item's switch, then goes back to your page. Before, it stopped with "Open Menu Bar in System Settings to let Enclosure Bar read its switches."

## 1.3.4

- The recording card's Turn Off button is now **Hide This Icon**, so it no longer reads as stopping the recording. The card's buttons are smaller and sit together on the right.
- Gemini CLI is now listed as **Antigravity CLI**, with its own icon. Its skill and MCP server go where Antigravity CLI reads them (`~/.gemini/config`), and an existing Gemini CLI install moves there on launch.

## 1.3.3

- While an app records and Enclosure Bar is hiding apps, an orange microphone (or camera) appears beside Control Center, standing in for macOS's own recording indicator, which hiding apps also hides. It shows up within a second of recording starting. Click it for a card naming the app that records, for how long, with buttons to bring that app forward or turn the indicator off. Your hidden apps stay hidden.
- Right-clicking an app in Enclosure Bar opens its context menu reliably, including Kilobat's. Apps that ignore Enclosure Bar's accessibility press, such as Kilobat, now open with a single click instead of needing a second one.
- Test sessions keep apps built outside /Applications visible, so agents can test a fresh build from Xcode or a build folder.
- Settings → Agents: Allow agents is a switch, and connecting agents appears below it once it's on. Agents are listed by their command-line names with their own icons, MCP tools are always added, the `enclosure-bar` command installs on its own, and Copy Steps sets up agent apps that aren't listed.

## 1.3.2

- Right-clicking an app's icon in Enclosure Bar now opens that app's own context menu, as a right-click in the menu bar would. Right-clicking anywhere else in Enclosure Bar still shows Enclosure Bar's menu.
- Enclosure Bar and Settings list only apps that are running. A hidden app that you quit stays hidden and comes back into Enclosure Bar, not the menu bar, when you open it again. Clicking an icon no longer launches a closed app and waits for it.
- The Settings window stays centered when you switch between Menu Bar and Agents.

## 1.3.1

- The Enclosure Bar skill for coding agents is rewritten. It checks Enclosure Bar's status first, asks before installing anything, spells out clear safety rules, and has a table of the commands it can use.
- **Connect your agents** in Settings and the welcome window installs the skill for your coding agents, with an **Also add MCP tools** option if you want the MCP server too, and **Other agent apps…** for setting up apps that aren't listed. The buttons for copying MCP configuration are gone.
- Installed skills now update automatically when Enclosure Bar updates.
- Scripts and MCP clients can pass a session ID when they end a test session, so cleanup only restores their own session.

## 1.3.0

- Moving icons works again on macOS 27.2.1. Every move in Settings, and every reorder Enclosure Bar makes itself, failed there with "macOS couldn’t place … there" after about 3.5 seconds. A move now usually finishes in about half a second.
- New agent setup. A new optional last step of the welcome window, and the new Settings → Agents pane, install the Enclosure Bar testing skill and MCP server for Claude Code, Codex CLI, Cursor and Gemini CLI, plus a shared skill in .agents. Enclosure Bar backs up each config it changes and leaves your other MCP servers alone. Installed skills update when the app does.
- The `enclosure-bar` command can now be put on your PATH from Settings → Agents (Homebrew installs it for you). Scripts can manage the agent setup with `enclosure-bar agents install`, `enclosure-bar agents status` and `enclosure-bar agents uninstall`.

## 1.2.0

- Coding agents and scripts can now control Enclosure Bar while they test an app. Through its MCP server or the `enclosure-bar ctl` command, an agent starts a temporary test session that hides everything else, keeps the app under test visible, finds its icon, and afterwards restores your menu bar exactly as it was, even if Enclosure Bar quit in between. Apps you hide yourself during a session stay hidden, and Settings is hidden while a session runs.
- Agents can save and apply presets of which items are visible.
- The new Agents menu has ready-made MCP configuration for Claude Code and Codex and a switch to turn agent control off.
- Kilobat's buttons are restored correctly. When several Kilobat buttons changed at once, Kilobat could undo one of them, leaving its Wi-Fi button visible during a session or Network / Ping hidden after it. Enclosure Bar now checks the result, applies undone changes again and tells you if Kilobat still refuses.

- Hidden items open faster. Enclosure Bar checks them as soon as they start appearing, remembers which icons needed the « overflow, and stops waiting for a preview once its position and image settle.
- The pill opens without a fade and reuses its icons and layout between clicks. Opening an item takes priority over fetching missing previews.
- Settings opens faster and shows your saved rows and icons instantly, even right after launch. You can move a tile immediately. Enclosure Bar checks the live rows before applying the move and asks you to choose again if the menu bar changed.
- Opening a macOS item reuses its Menu Bar switch when it is still available. Sound and other "Show When Active" items now need only one visit to their mode menu to switch to "Always Show".
- Enclosure Bar leaves an open System Settings window on the pane you chose. If it needs a switch there, it asks you to open Menu Bar.
- On launch, Enclosure Bar hides saved third-party apps together. Moving an item and refreshing Settings after an app launches also require fewer menu bar reads.
- Kilobat now follows the same pointer-free opening behavior as other apps. If its button ignores the open request, it stays visible for you to click.

## 1.1.10

- Sound opens from Enclosure Bar again. When Sound is set to "Show When Active" in System Settings → Menu Bar, it stayed out of the menu bar unless audio was playing, so opening it failed after a 10-second wait. Enclosure Bar now switches it to "Always Show" while it is open and back to "Show When Active" afterwards. The same applies to Focus, Display, Now Playing and the other items with that setting.
- The item you click in the pill shows a spinner until its menu opens, and if one of macOS's own items can't be shown, you hear about it within a few seconds instead of after 10.

## 1.1.9

- The first time Settings opens after launch, its rows show a spinner and "Reading the menu bar…" until the items appear, instead of looking empty.

## 1.1.8

- Fixes icons in Settings that showed part of an app's menu, like "View", or the « button after you opened apps from behind the « overflow. Enclosure Bar no longer saves an icon while the overflow is open, and repairs icons that were affected. Those show the app's icon until Enclosure Bar captures the real one again.
- If System Settings can't be read, for example right after a macOS update, Enclosure Bar still hides your apps. It also restarts System Settings when it is stuck without a window.

## 1.1.7

- Opening a hidden app that isn't running, such as 淘宝桌面版, now starts the app and opens its menu once its icon appears, instead of showing "… is not currently offering this menu bar item". Enclosure Bar also waits longer for slow apps to show their icon.
- Hidden apps whose icon lands behind macOS's « overflow next to the notch now open too. Enclosure Bar briefly shows the overflow and closes it again after the menu closes.
- Enclosure Bar no longer moves the pointer to open an app. If an app doesn't open from Enclosure Bar directly, its icon now stays in the menu bar for 10 seconds so you can click it yourself, and longer while the pointer is on it. Kilobat's buttons still need a real click; the pointer goes back where it was right after.
- Quitting Enclosure Bar while one of its messages is open no longer freezes the message.

## 1.1.6

- Right-click Enclosure Bar for the same options as the menu bar icon: Settings, Check for Updates, show or hide the menu bar icon, Pause and Quit. With the icon hidden, this is the quickest way to reach them.

## 1.1.5

- Apps you launch or quit while Settings is open now appear in or leave the rows on their own, a moment after their icon shows up in the menu bar.

## 1.1.4

- Settings opens immediately and shows your last rows while it reads the menu bar. Real icons fill in as they become available.
- Moving items between rows or past the « overflow takes less time. Enclosure Bar still checks each move against the actual menu bar before accepting it.

## 1.1.3

- Moving an item in Settings now works when it sits in macOS's overflow, behind the « button next to the notch. Enclosure Bar briefly shows the overflow, moves the item and closes the overflow again, instead of failing with "macOS couldn’t place … there".
- If another app's window over the menu bar, such as a notch app, still keeps an item from moving, the message names that app.

## 1.1.2

- Show who is recording no longer brings hidden apps back while you play music or video. macOS's Siri listener reads the microphone then, without macOS naming it as recording, and Enclosure Bar counted it. With the bar this full, the returning apps overflowed behind macOS's own « button.
- Hidden apps come back only once a recording has lasted a few seconds, and hide again a few seconds after it stops, instead of flickering when an app opens the microphone briefly.

## 1.1.1

- Enclosure Bar waits longer for a slow System Settings before showing "Couldn’t read the switches in System Settings → Menu Bar", as it can be on a new Mac.
- When that message does appear, Copy Diagnostics now includes what System Settings showed at the time, so the cause can be found.

## 1.1.0

No new behavior since 1.0.21. 1.1.0 rounds up what changed since 1.0.0:

- Pause Enclosure Bar, in the menu bar icon's menu, brings every hidden item back until you resume.
- Hidden apps stay hidden during calls. Turn on Show who is recording to bring them back while a microphone or camera records, so macOS can name the app.
- Hidden apps sit at the left end of the menu bar, so when they come back the right side keeps the order you set.
- A welcome window lists the permissions Enclosure Bar needs, a drag-to-install window sets it up in Applications, and Homebrew and disk image installs are available.
- Settings → Copy Diagnostics copies a report to send with a bug report.
- Settings and the welcome window are checked automatically before each release, so a window that grows too wide or cuts off its bottom can't ship again.

## 1.0.21

- The bottom of the Settings window is no longer cut off. 1.0.20 sized the window before wrapping the longer option descriptions, which pushed the footer against its edge.

## 1.0.20

- The Settings window is back to its usual width. A long option description had stretched it; descriptions now wrap.

## 1.0.19

- Hidden apps now sit at the left end of the menu bar, so when they come back (Show who is recording, Pause or quitting) the right side keeps the order you set. Turning on Show who is recording moves the apps you already hide there, one at a time; apps you hide from now on are moved there first.

## 1.0.18

- Hidden apps stay hidden during calls. Show who is recording is now off by default: macOS still shows the orange dot by the clock while the microphone is on. Turn it on to bring hidden apps back while recording, so macOS can also name the app. macOS hides that name while any app is hidden, even the recording one.

## 1.0.17

- Hiding or showing macOS's own items (Spotlight, Sound, Wi-Fi) no longer fails with "System Settings could not change the Menu Bar switch" when System Settings is slow to respond, as it can be right after an update.

## 1.0.16

- Show who is recording no longer brings every hidden app back when nothing is recording. Some apps keep the microphone switched on without listening, and Enclosure Bar took that for a recording. It now counts only apps that are actually recording, as the macOS recording indicator does.
- Copy Diagnostics reports which apps are recording and whether hiding is lifted for them.

## 1.0.15

- Temporarily Disable Enclosure Bar is now called Pause Enclosure Bar, and has its own section in the menu bar icon's menu.

## 1.0.14

- Temporarily Disable Enclosure Bar, in the menu bar icon's menu and at the end of Settings, puts every hidden item back in the menu bar until you turn it off again or relaunch. Handy for ruling Enclosure Bar out when something in the menu bar misbehaves.
- The options in Settings take less room and start with updates and launch at login.

## 1.0.13

- Settings and the welcome window open in the center of the screen instead of off to the side.

## 1.0.12

- Internal cleanup with no visible changes. Saved choices load exactly as before.

## 1.0.11

- While Settings or the welcome window is open, Enclosure Bar appears in the Dock and in ⌘Tab, with its own menu, so a window behind other apps is easy to bring back. It leaves the Dock when they close.
- The update windows show the Enclosure Bar icon instead of a blank one.

## 1.0.10

- Settings names menu bar apps that macOS hides because they run from outside Applications, which it does whenever Enclosure Bar is hiding apps.

## 1.0.9

- Enclosure Bar only hides apps when it runs from /Applications (or a folder inside it). macOS ignores its rule in ~/Applications, where Enclosure Bar would have hidden its own icon.
- Settings shows Enclosure Bar's own tile as soon as its menu bar icon appears, instead of after a fixed wait.

## 1.0.8

- A new installer window: drag Enclosure Bar into the enclosure.
- Closing the welcome window after allowing Accessibility now applies your saved choices, like Continue does.
- Copy Diagnostics waits for menu bar changes in progress, so its report never catches an item mid-move.

## 1.0.7

- With Keyboard navigation turned on, Enclosure Bar no longer opens with a focus ring around its first icon. Tab still moves to the icons.

## 1.0.6

- Fixed Settings showing apps in a scrambled order, and reordering not sticking, on Macs where macOS keeps a stale second copy of the menu bar. Enclosure Bar read that copy, which has no positions for apps.

## 1.0.5

- A welcome window on first launch lists the permissions Enclosure Bar needs, with a button for each, and shows when each one is granted.
- Settings → Copy Diagnostics copies a report about this Mac's menu bar (displays, permissions, every item's position and recent reorder attempts) to send with a bug report.
- Each release also comes as a disk image: drag Enclosure Bar onto Applications.

## 1.0.4

- Menu-bar-only apps (such as Pacemark) launched while Enclosure Bar is hiding apps now appear in the menu bar. Before, they stayed hidden until another app launched or quit.
- Install with Homebrew: `brew install --cask kezaer/tap/enclosure-bar`.

## 1.0.3

- New app icon: the glass capsule, holding three menu bar items.

## 1.0.2

- Settings stays in front while it moves items in the menu bar, instead of dropping behind other windows until the move finishes.

## 1.0.1

- Enclosure Bar's own menu bar icon can be reordered in Settings (drag, or Move Left / Move Right). It still can't be hidden.
- Its tile now appears and disappears in Settings as soon as the icon is turned on or off.
- System Settings is only opened when a system item (Wi-Fi, Sound, Spotlight…) needs its switch, not at every launch or when opening a hidden app. Settings stays usable if System Settings can't be read.
- A copy run from outside the Applications folder no longer shows an error at launch.
- The old pre-release settings file is removed after migrating.

## 1.0.0

First public release.

- Tuck menu bar items into a floating glass capsule. Open it by clicking an empty spot in the menu bar, pressing ⌥Space, or clicking the Enclosure Bar icon.
- Settings shows the real menu bar icons. Click an item to move it between the menu bar and Enclosure Bar; drag, or use the Accessibility actions, to reorder the real menu bar.
- Third-party apps are hidden through macOS's own menu bar allow-list, which macOS lifts by itself if Enclosure Bar quits or crashes. System items (Wi-Fi, Sound, Spotlight…) use their System Settings → Menu Bar switch, which is turned back on when the app quits.
- While a microphone or camera is in use, hidden apps return to the menu bar so macOS can show which app is recording (can be turned off).
- Seven small icon styles, or no menu bar icon at all.
- Offers to move itself into the Applications folder, where macOS honors the allow-list.
- Automatic updates through Sparkle, signed and served from GitHub releases.
