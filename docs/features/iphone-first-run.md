# The first runs of the iPhone apps

Aere Browser and Aere Agents each have their own first run. Neither mentions the other one. Mockups: https://claude.ai/artifact/XgpS9vrX7Poqcgk9fUjnST

## Where it is

| What | Where |
| --- | --- |
| Which page comes when, its words (Aere Agents) | `phone/Kit`: `PhoneFirstRun`, `PhoneFirstRunWords` |
| Finding a Mac on the Wi-Fi, and the direct connection to it | `phone/Kit`: `PhoneMacFinder`, `PhoneDirect` |
| Which page comes when, its words (Aere Browser) | `phone/BrowserKit`: `PhoneSpacesRun` |
| The page, the drawing, the film on the drawn Mac, the lessons, the pictures of the machines | `phone/Shared/FirstRun/`, in both apps |
| What starts and ends it | `phone/Aere Agents/FirstRun/`, `phone/Aere Browser/FirstRun/` |

The logic has no SwiftUI in it and takes its surroundings as a "world" (the Macs, the finder, iCloud, a clock that can run faster), so its tests run without a phone.

## Aere Browser

Its name, then the Spaces found in iCloud, then the app with a few moves to try, among them pulling the page away and back. While there are none, a film shows where Sync is on the Mac, and the Spaces come by themselves once it is on.
Who has none makes one of their own: a color, and some sites to pick. It asks no question of iOS.

- The icons of the sites to pick are fetched from those sites when that page opens (`PhoneStart.offered`).

- The phone only ever joins the copy in iCloud. A Mac starts it.
- Not Now with Spaces on the page: they aren't offered again by themselves. Settings still has them.
- A phone with tabs, pins or Spaces never sees it, nor one where the app can't read what it has (`PhoneSpacesRun.start`).
- Later, from Settings, the page also asks about pins, folders and Spaces that only this phone has: "Keep what's here" is on, and says what the Macs get or what this phone loses.
- When iCloud hangs after Bring Them In, the person can go on after a few seconds, and the Spaces come by themselves.

## Aere Agents

Its name, then the Mac shows up by itself, the same number stands on both, and the person presses Allow on the Mac. Then alerts, if this Mac can send them (not in a released app yet, [why](iphone-app.md#alerts)), and the first page with one move to try: writing a message. Look Around First has four, with the pretend Mac's questions. The same pages, from the second on, add another Mac later.

- `PhoneMacFinder` looks for `_aere-direct._tcp`, the service two Macs find each other with. It needs `NSBonjourServices` and `NSLocalNetworkUsageDescription` in the app's Info.
- No API tells whether Local Network is allowed. After a No the browser still says "ready" first and "waiting: PolicyDenied" a moment later, so a refusal counts only once it has stood for 0.8 seconds.
- The number is made anew each time and never kept. Being killed, locked or called away leads back to looking for the Mac.
- A Wi-Fi that keeps devices apart often still lets Bonjour through. The Mac says its Tailscale addresses there, and Connect tries them at the same time as the network's own.
- A phone that doesn't see the Mac at all (mobile data, another network) scans its code: Settings, Your Machines, It Doesn't Show Up, Connect an iPhone (hidden for now, see [Your Machines](your-machines.md)). Or its link is pasted. The number is compared all the same.
- Somebody who said No to Local Network can still use the code: Connect Another Way.
- When nothing gets through, the cord falls short of a sleeping Mac, and the page says where Tailscale is missing (`PhoneFirstRun.Trouble.apart`). It says that the Mac went away only when it left the network or the line dropped, and goes on by itself once Tailscale is on.
- Look Around First opens the pretend Mac of `PhoneDemo`. Connect Your Mac in there goes straight to looking.
- Taking the last Mac off starts the first run again, under the page Your Macs. When a Mac is then connected on that page, the one below is over (`PhoneFirstRun.isOvertaken`).

## Rules for a new page

- At most two buttons, no page counter, and every page can be left without losing anything.
- A question of iOS comes only right after the button that needs it.
- One drawing for all pages (`FirstRunScene`): things move, nothing pops in. The line between phone and Mac is as untangled as the connection is far along.
- With VoiceOver, pages that would go on by themselves wait for a button.
- A page that waits for something sets `FirstRunScene.isWaiting`: the title's cursor blinks, and the line runs from the phone to the Mac or the empty slips' dashes go around, where the page has them. Under Reduce Motion only the cursor blinks. A waiting page never stands quite still.
