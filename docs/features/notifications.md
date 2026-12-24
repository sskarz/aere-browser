# Website notifications

A site can ask to send notifications as in Safari: after a click, a prompt shows in that tab. Allowed notifications appear in Notification Center with the site as subtitle. A click on one selects its tab.

## How it works now

Files are in `Features/Notifications/`. Answers are per profile and origin, in `site_settings` (`notifications`, `notifications_at`).

### Why a script in the page's own world

WKWebView has no API for web notifications. WebKit ships an inert `Notification`: `requestPermission()` answers "denied" without asking (#152). A page only sees objects of its own world, so Aere's `window.Notification` has to live there. The owner approved this on 2026-12-03. Every other script in the page's own world needs the same question.

The shim is a convenience and **not a security boundary**. A page can replace it, lie about a click, or send any message itself (#153). Every rule that protects the person is enforced in `NotificationManager`.

### The shim (`NotificationPageScript`)

- Only in secure pages: https, or http on `localhost`, `127.0.0.1` and `[::1]`. Not in documents the site puts in a sandbox, where `window.origin` differs from `location.origin` (#163).
- A frame gets the top window's object when it and all its parents have the same origin. Any other frame keeps WebKit's inert one.
- `Notification.permission` is read before any message could be answered. So the answer for the origin is baked into the script when the response arrives (`WebKitTab.prepareNotificationShim`, #154). A pop-up shares its opener's script controller, so a bake belongs to the controller, not to the tab (#161).
- One `sync` message per document is held open and answered when the permission changes or when a notification is clicked or closed. A document gets only the events of its own origin (#162). A page back from the back-forward cache listens again (#164).
- `window.webkit` reads `undefined` for the page; it can't be deleted.

### What the app checks

- **Origin** from WebKit's frame information. Main frame and secure origins only.
- **Shape:** at most 16 keys, exact types, title 256, body 2048, tag 128 and language 35 UTF-16 units. Titles become one line; control characters and text-direction overrides are removed.
- **A real press:** a request needs a mouse or key press on that web view in the last 5 s, seen by `AereWebView` (#156). Esc doesn't count, and a new page forgets the press, so a click on a link is no permission to ask for the page behind it (#160).
- **One prompt per tab.** At most 8 further requests wait for its answer; the others get "default". After Don't Allow there is no further prompt.
- **Rate:** 20 notifications per profile, origin and minute, and 200 messages per tab and second.
- The event log never holds titles or bodies.

### The prompt

A `TabNoticeView` that guards its answers (#155): no Return or Esc, no focus, and presses in the first 0.5 s don't count. Only a press is remembered. A prompt that goes with its page or tab stores nothing.

### Delivery

- `SystemNotificationSink` talks to `UNUserNotificationCenter`. macOS is asked for permission when the first site is allowed. The site is shown as subtitle, so a page can't pose as another app.
- `RecordingNotificationSink` is used in the test host and with `--ui-testing`.
- A tag replaces the shown notification of the same profile and origin.
- Notifications belong to their tab: closing the tab, quitting, or deleting the profile removes them.
- A click selects the tab and fires `click` in the page. A sleeping tab is only selected. If the tab is gone, or was a Peek or Little Arc, the site's start page opens in a new tab. The origin in a click must be in its normal form (#165).

### Changing an answer

- Site Settings has a Notifications row: Ask, Allowed, Blocked, with Reset.
- Settings ▸ Websites & Extensions ▸ "Allow websites to ask to send notifications" (on by default). Off means that sites without an answer read "denied"; sites already allowed keep working.
- Clear Browsing Data with cookies and site data removes answers given in the range. Forget This Site removes those of the whole site.
- Open pages learn of every change at once.
- Private windows deny everything and remember nothing.

## Limits

- **The real Notification Center path is never run by a test:** permission, banner, sound, a real click, a click that starts Aere, and a click for a tab in another Space or window need a check by hand.
- If macOS doesn't allow Aere's notifications, sites still read "granted" and nothing appears, as in Safari.
- No push and no service workers: a site can't notify without an open tab. Most "web push" sites therefore can't use this.
- Icon, image, badge, action buttons and vibration are not shown. `requireInteraction` is left to macOS.
- While the tab shows another origin, at most 32 events wait for the page; they are dropped if it doesn't come back.
- Any real press on a page lets that page ask for 5 s, whatever the press was for.
- A request sent just before a navigation commits could show its prompt over the next page. The answer still goes to the origin that asked.

## How it is tested

`Features/NotificationsE2ETests.swift` and `+Origins.swift`. 127.0.0.1 and localhost are two secure origins; an insecure page is loaded from a string for `http://127.0.0.2`. The tests press for real on the page and on the prompt, fake activation in the page, forge messages straight to the manager, and check every length at the limit and one past it. They also cover pop-ups, frames, sandboxed pages, profiles, relaunches and an old database.
