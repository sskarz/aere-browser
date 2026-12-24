# Passwords: save, fill, manage

Aere offers to save a login after it is submitted, suggests saved logins under a login field of the same origin, and fills one in a page only when the person picks it. The Passwords card lists, searches, copies, adds, edits and deletes them.

Other pages: Check Passwords (compromised, reused, weak), and CSV import, in [security-2026-12-10.md](security-2026-12-10.md); Use Strong Password in [privacy-2026-12-10.md](privacy-2026-12-10.md). Passkeys don't work yet ([roadmap.md](../roadmap.md)).

## How it works now

### Where logins are kept

- **The app:** `KeychainPasswordStore`, one generic-password item per login in the login keychain, on its own serial queue. The service is `com.sanskarthapa.Aere-Browser[.dev].passwords.<profile>`, so profiles and the Dev app never see each other's logins. The account is `"<origin> <user name>"`; dates and names are JSON in `kSecAttrGeneric`.
- It uses the login keychain and not the data-protection keychain, because that one needs an access-group entitlement and a provisioning profile.
- **Tests and `--ui-testing`:** `InMemoryPasswordStore`, one per storage id, so a relaunch in a test finds the same logins. The Keychain store refuses to run in a test host (`isAllowed`), as a second lock.
- "Never for This Site" answers are in SQLite (`password_exceptions`), per profile.
- `SavedLogin` never holds the password. It is read only for a fill, a copy, an edit, an Undo or a check.
- Deleting a profile empties its keychain items and its exceptions.

### Origins

`PasswordPolicy` compares scheme, host and port exactly. `www.example.com` and `example.com` are different. Only https, or http on `localhost`, `127.0.0.1` and `::1`. The origin always comes from WebKit's frame information, never from the page's message.

### Seeing a login

`PasswordPageScript` runs in the isolated `"aere"` world, in the main frame only.

- A normal submit is reported at once. A submit that the page cancelled, Return in a field, or a click on a button starts a 10 s watch: the login counts when the password field goes away or the address changes, also when the page is left within 3 s.
- A wrong password that leaves the form in place reports nothing, and typing in the field again forgets the attempt (#127).
- With several password fields: `autocomplete="new-password"` wins; two equal ones are a sign-up; of three, where the last two agree, the new one counts. Anything else offers nothing, rather than the wrong one.
- `autocomplete="off"` is ignored, as in Safari and Chrome.
- User names over 512 characters and passwords over 4096 are refused, never cut.

### The save banner

`PasswordSaveOffer` belongs to the tab, so it survives the page change after a submit. It names the origin that was typed into, even after a redirect. It takes no focus and lets clicks beside it through. Buttons: Save or Update, Not Now, Never for This Site. Presses in its first 0.5 s don't count, because a page could swap the offer under the pointer (#186).

### Suggestions and filling

- They show only for a field the person can see (`onScreen`: size, opacity, inside the view, #134), in a page with keyboard focus (#133), on the saved origin.
- The card shows at most 6 user names, never a password. ↓ ↑ and Return choose; the window sees these keys before the page. Clicks in the first 0.5 s after the card appears or moves are ignored (`SuggestionsLayer.clickDelay`, #132).
- Nothing is filled into a page without a choice. The origin is checked again in the app and in the page script; values go as call arguments, never into script text.
- `input` and `change` events are sent, so framework forms notice.
- Esc, a click elsewhere, losing focus, scrolling away and a new page close the card.

### A site's HTTP sign-in sheet

The one exception: Aere's own sheet for HTTP sign-in opens with the login used last for that exact origin already typed in (`PasswordManager.httpLogin`; never in private windows or agent tabs). The person still presses Log In. With "Remember", the login waits up to a minute until the sign-in worked, then it is saved. More: [pages-2026-12-13.md](pages-2026-12-13.md).

### The Passwords card

Settings ▸ Passwords & Addresses, Tools ▸ Saved Passwords…, or "Passwords" in the Command Bar. It isn't called "Passwords…" in the menu, because macOS adds its own item of that name (#130). It shows the current Space's profile.

- Copying, editing and deleting a password ask for Touch ID or the Mac's password, then not again for 5 minutes while the card stays open.
- A copied password is marked as concealed for clipboard managers. It leaves the clipboard after 60 s, or on quit, unless something else was copied since.
- The editor never shows the saved password; an empty field keeps it.
- Delete works at once, with Undo. The login leaves the Keychain and waits only in memory (`RemovedLogin`), so after a quit or a crash it stays deleted. If the Keychain won't hand it over, Aere asks first, because there would be nothing to undo with. If it refuses the Undo, the Undo is offered again.

### Private windows and agents

Private windows never save, suggest or open the card. Tabs that an agent controls get no autofill.

## Security rules for a review

- A password may exist only in the Keychain, in the page script's message, in an open offer, in the arguments of a fill, in the editor's secure field, in the HTTP sign-in sheet and its waiting save, in a CSV import while it runs, in a Use Strong Password offer, in an Undo, and on the clipboard after a confirmed copy.
- It never goes to SQLite, logs, accessibility values, labels, tooltips or descriptions. `PasswordSaveOffer` hides it from `dump` and `Mirror` too (#135). The event log holds origins and outcomes only.
- The page can't call `__aerePasswords`, can't send Aere's messages, and its own changes to DOM functions are never called.

## Limits

- **Never run by a test:** the Keychain store, a real Touch ID prompt, the general clipboard. Check by hand on a real build after a change there: save, update, fill, copy, delete, delete a profile.
- An item written by an app with another signature can make macOS ask for permission.
- Without a password on the Mac, copying is refused.
- Logins inside frames are neither saved nor filled, also in frames of the same site.
- When the user name and the password are on separate pages, the login is saved without a user name.
- Fields in shadow DOM, `contenteditable` and canvas are not seen. A login that keeps its password field on screen after success is not offered.
- More than 6 logins for one site: the rest are only in the Passwords card.
- A sign-in form that sends by GET leaves the password in the address and in History. That is the site's leak.
- If Aere crashes, a copied password stays on the clipboard.
- A page can reopen the card with a made-up `mousedown` on its focused field. Each time the 0.5 s starts again, so it can annoy but not fill.
- A save at the same moment as deleting the profile relies on the store calls running in order. The serial queue gives that, nothing enforces it.

## How it is tested

`Features/PasswordsE2ETests.swift`, `+Hostile.swift`, the strong-password and password-health tests, and `Aere BrowserUnitTests/Passwords`. All passwords are fake, and the pasteboard is a private one. They cover a page world that hooks and fakes everything it can, "click twice" bait, invisible fields, other ports and spellings of a host, navigations during a fill, odd values up to the limits, 530 logins, and a look for the password in every view, event and description. Real keys and clicks travel in separate queues, so a test must let keys arrive before it moves focus (#126).
