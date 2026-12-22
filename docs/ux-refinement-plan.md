# UX refinement plan

_Drafted 2026-12-21, after the "streamline nav, settings and reader bars" pass (commit 1250427, branch `feat/ux-streamline-and-now-playing`)._

## 1. What the last pass actually changed (phone)

The device build of Dec 20 at 8:27pm contains all of it. Most of it lives in chrome, menus and gestures, not in the screens you look at most.

| Where | Before | Now | How to see it |
|---|---|---|---|
| List top bar | ☰ · title · search · view · **refresh · mark-all-read** | ☰ · title · search · view · **…** | Tap **…**: Mark all read, Refresh, Add, Manage, Settings |
| View names | "All articles", "Last 24 hours" | "All", "Today" | Title bar and drawer |
| Drawer footer | Add · Feeds · Settings bar at the bottom | Gone. Gear beside "Feed Me"; **Manage** and **+ Add** pills on the Subscriptions heading | Open ☰ |
| Feed long-press | Nothing (only folders had a menu) | Refresh · Move to folder… · Pair… · Unsubscribe (with Undo) | Long-press a feed in the drawer |
| Move to folder | Edit in Manage feeds | Sheet with folder chips and a "new folder" field | Feed long-press → Move |
| Reader bottom bar | back · prev · next · unread · star · full · share · open (8) | back · star · full · **Aa** · share · **…** (6) | Open any article |
| Appearance | Only in Settings | **Aa** sheet: theme, typeface, A−/A+ size, line width | Reader → Aa |
| Confirmations | System `confirm()` alert | In-app sheet with a red destructive button | Unsubscribe, Reset |
| Settings | Short sheet, one long list | Full-screen, grouped cards, "Advanced & data" folded away, shorter captions | ⚙ (you saw this) |
| Now Playing | Lock screen sometimes out of sync | Sync gaps fixed (native) | Lock screen while a podcast plays |

## 2. Evaluation

**Why it feels like almost nothing changed.** Icons were swapped in place: the list bar still has five icons and the reader bar still has a row of icons. The article list, the cards, reader typography and Now Playing were not touched, and they fill about 95% of your screen time. The new abilities sit behind long-press and **…**, which nobody finds without being told.

**Worth keeping**
- **Aa sheet.** It brings the most-used setting to where you read, the way Apple Books and Safari do.
- **Grouped Settings.** It's the one change that clearly reads as more polished.
- **Feed long-press menu and Undo on Unsubscribe.** They save trips to Manage feeds, and undo is safer than a confirm dialog.
- **In-app confirm sheet.** It matches the rest of the app.

**Questionable**
- **Mark all read is now two taps.** In a feed reader that's a primary action, even though each group still has its own Mark read button. Consider bringing the icon back and dropping Refresh, since pull-to-refresh covers it.
- **Prev/next left the reader bar.** The "Up next" card at the end of an article helps, but you can't move to the next article mid-story without the **…** menu. A horizontal swipe between articles would fix this better than buttons.
- **"Today" actually means the last 24 hours.** At 8am, "Today" shows yesterday morning's stories. Either rename it or make it mean the calendar day.
- **Long-press has no hint.** Nothing shows that it exists.

## 3. Decisions (2026-12-21)

1. **Keep the hamburger menu.** Add a setting, *Menu button: top left / bottom right*. Bottom right makes it a floating button for one-handed use.
2. **Mark all read takes one tap.** The top bar gets its icon back. The end of the list also gets a **Mark all as read** button that clears the rows with a short, playful animation. Articles that arrived during this session and haven't been seen yet (the "N new" above you) are never included.
3. **"Today" becomes "Last 24 hours".** The rolling window is the more useful one: a calendar day would be nearly empty at 7am. The label now says what it does.
4. **Compact rows by default.** Cards are one tap (or a pinch) away; tapping a row opens it full screen.
5. **Remove the shelves ("stacks") and the scrolling pill row.** The drawer is the one way to navigate.

## 4. Workstreams

| # | Workstream | Scope | Wave |
|---|---|---|---|
| A | List & navigation | Remove chips and shelves; compact default with quick switch to cards; option for a bottom-right menu button; one-tap Mark all read plus a button at the end of the list with an animation; never mark unseen new arrivals; rename "Today" | 1 |
| B | Reader pager | Swipe left/right between articles in the reader, with neighbors pre-rendered and cached so it stays at 60fps; Previous/Next removed from the … menu | 1 |
| C | Add Feed & Manage Feeds | Redesign both screens | 1 |
| D | BBC duplicates | Find the cause (BBC changes `#0`/`#1` fragments and tracking parameters on the guid between refreshes); normalize keys, merge existing duplicates | 1 |
| F | Listening widget fallback | After ~2h without playback, the widget shows a grid of favorite shows with unread badges; one slot is always "previously playing" | 1 |
| E | Priority shows & Shows view | Mark podcast/YouTube feeds as priority: their unread items lead the list until read. A "Shows" view lists video and podcast providers with unread badges | 2 |

Shared contract between E and F: a feed object gets `priority: true`. The page's widget snapshot gains `shows: [{id, title, kind: "podcast"|"video", unread, art, priority}]`, ordered priority first, then by unread count. `feedme://feed/<id>` opens that feed.

Every UX change ships with before/after phone-sized screenshots.

## 5. Later (not scheduled)
- iOS-style large title that collapses on scroll; skeleton loading states.
- Reader bar hides on scroll; Mark unread on long-press of the star.
- Consistent icon set, sheet detents, Dynamic Type mapped to `--fa`/`--fc`, consistent haptics.
- First-run hints for long-press and swipes; extend the Tour.

## 6. Status (2026-12-21)
Everything in section 4 is merged on `feat/ux-streamline-and-now-playing` and installed on the iPhone (Release, built 17:56).

Tests on the merged branch:
- List/nav suite: 79 checks
- Pager suite: 37 checks
- `scripts/check-dedup.mjs`: BBC dedup against real captures
- Shows/priority/Manage/Add smoke test
- `nativetest-sim.sh`: all native checks, including the widget's 2h grid and `feedme://feed/<id>`

BBC root cause: BBC bumps a numeric fragment on the guid when it republishes a story (`…/articles/cq1jjlkn8254o#1` → `#5` between two fetches). Stories also appear in several BBC feeds. Keys are now normalized, existing duplicates collapse once at load, and a story that's in two feeds shows once.

Open items to check on a device:
- Pinch to switch layout
- Swipe-between-articles feel inside wide tables
- Tapping tiles in the small widget: iOS gives the small size one link, so only Resume is per-tile
- Artwork download for the widget over HTTPS
