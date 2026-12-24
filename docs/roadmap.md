# Roadmap: what isn't built

Milestones M1 to M18, the owner's report rounds and both gap rounds are done. What each brought is in its feature page ([index](README.md)); the old tables with dates, test counts and lesson numbers: `git show 33af8dbc:docs/roadmap.md` and `git show 33af8dbc:docs/development.md` ("Roadmap & Status"). Smaller open points are in [current-state.md](current-state.md).

| Missing | Why, and where it stands |
|---|---|
| Passkeys | Waits for Apple (below). Until then sites fall back to passwords. |
| Sync, further steps | The first step is built ([sync-design.md](features/sync-design.md)). Open: other Macs' tabs as a list, notes, sketchbooks, Boosts, history. |
| Live shared Spaces | Need sync and sharing rules. Sharing a Space as a page, Markdown or links works without a server ([shell-2026-12-10.md](features/shell-2026-12-10.md)). |
| Push notifications from sites | Decided against on 2026-12-03: no Push API and no service-worker notifications. |
| Cards in autofill | Decided against: addresses only. |
| A local AI model beside Apple's | Put off by the owner. Candidates and rules: [m16-ai-draft.md](features/m16-ai-draft.md). |
| Mods, extensions made by agents | Put off on 2026-12-10. Research: [mods-2026-12-10.md](research/mods-2026-12-10.md). |
| Redo on sketchbooks | Undo is built, redo isn't. |
| A Focus filter that hides other Spaces | Needs work in the sidebar. |

## Requesting the passkey entitlement

Source: Apple's entitlement page, read 2026-12-03 (https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential).

1. **Account.** Join the paid Apple Developer Program. Apple's page says the request must come from the **Account Holder** of an **organization's** developer account. Other roles (Admin, Developer…) get "Your account can't access this page". Whether an individual (sole-developer) account is accepted is not stated; an organization account needs a D-U-N-S number.
2. **Register the App ID** `com.sanskarthapa.Aere-Browser` in Certificates, Identifiers & Profiles, and create the Developer ID Application certificate (also needed for notarisation).
3. **Fill in the form** "macOS Browsers Passkeys": https://developer.apple.com/contact/request/macos-browsers-passkeys/ (signed in as the Account Holder). Apple reviews each request against these criteria, which Aere already meets:
   - `http` and `https` are declared in Info.plist (`CFBundleURLTypes`).
   - On launch the app offers a field for typing a URL (the address pill / start page).
   - Opening an http(s) URL goes straight to that page and renders it unchanged (no unexpected redirects or injected content; safe-browsing warnings are allowed).
4. **When granted,** Apple adds it to the account as a *managed capability*. Turn it on for the App ID, regenerate the Developer ID provisioning profile, and add `com.apple.developer.web-browser.public-key-credential` = `true` (Boolean) to `Aere_Browser.entitlements`. Then build passkey support: WebKit's WebAuthn requests go to the system passkey sheet, which lists Apple Passwords and enabled third-party providers (1Password, Bitwarden…).
5. **Known reports (Apple Developer Forums, not official):** requests can sit in "Submitted" for a while; one developer still saw error 1004 after approval, so plan a test pass on a signed build.
6. **What the form actually asks (opened 2026-12-03 from the owner's individual account, team UK7W47N4TX — it was accessible, so an individual Account Holder can at least file it):** name, email and organisation are prefilled; App Name; App Store URL (optional); App Apple ID (optional); Bundle ID; "Is your app a web browser on macOS?"; "Does your web browser support WebAuthn for web content?"; "Do you plan to integrate your WebAuthn implementation with passkeys saved in iCloud Keychain?"; and a **required public link** where Apple can learn about and download the browser (plus evaluation credentials if a download needs an account).
7. **Submitted 2026-12-09 — request ID `BGKZA2A528`.** The first try was refused with "The provided bundle id is not valid or associated with your account": the form needs the bundle ID registered first, so step 2's App ID `com.sanskarthapa.Aere-Browser` (explicit, description "Aere Browser", no capabilities beyond Apple's default In-App Purchase) was registered on team UK7W47N4TX, then the form went through. Answers: App Name "Aere Browser"; web browser: Yes; WebAuthn: Yes (WKWebView, through the system passkey sheet); iCloud Keychain: Yes; link: the public repo and the beta 1 release. Waiting on Apple; when granted, continue at step 4, and take out the note in Settings ▸ Passwords & Addresses (`AereSettingsPaneView.passkeysNote`).
