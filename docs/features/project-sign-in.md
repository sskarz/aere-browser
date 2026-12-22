# Signing in to a project's tool

(2026-12-22, part 5 of 5, after [a project's own tools](project-tools.md) and [the marketplace](project-marketplace.md).) Many tools at a web address have no key to paste. They want the person to sign in on a page (OAuth). Aere does that once for each tool of each project, and all four agents use it.

## For the person

A tool that wants a sign-in says so where the person meets it: the tool card's button becomes **Add and Sign In**, and a row, also a plugin's, says "Sign in to use it" with a **Sign In** button.

**Sign In** opens the service's own page in a tab. When the person is done there, the tab closes, the project's page comes back, and Aere checks the tool. Until then the row says "Waiting for you to sign in…" with **Cancel**; closing the tab alone doesn't stop the waiting. Aere waits 15 minutes. The page opens only in the project's own Space, because another may have another profile, where the person is somebody else.

After that the row says "signed in". Its menu has **Sign In Again…** (another account, or when the tool needs to be allowed more) and **Sign Out**. Each project has its own sign-in, so two projects can use the same service as two people.

A sign-in goes with its tool, and Undo brings both back. It also goes when the tool gets another address.

Not every service lets Aere in. Some have no page for apps they don't know (GitHub, Figma). The row says so. Where the service gives out keys, a key works.

## How it works

The rules are MCP's authorization specification of 2026-07-28, in `ProjectToolOAuth`.

1. **The tool says no** (401) and may say where its description is (`ProjectToolSignInChallenge`). Else Aere looks in the two usual places.
2. **The description names a service.** It has to be about the tool's own address (RFC 9728), or Aere stops.
3. **The service's description** (RFC 8414 or OpenID) has to be its own, and has to offer PKCE with S256. A service without is refused.
4. **Aere registers** as "Aere Browser", anew at each sign-in. It never uses another app's id.
5. **The page opens** with PKCE, a one-time `state`, and the tool's address as `resource`, so the token is for this tool only. The answer comes back to a port on this Mac that is open only while Aere waits. An answer from another service than the one asked is refused (RFC 9207).
6. **The code becomes a sign-in**: a token that lasts a while, and mostly a renewal key.

Every address on the way is `https` on the internet, or on this Mac or the home network when the tool is too. A tool on the internet can't send Aere to a machine at home, nor to a name only a home or office network has.

**In a chat.** Aere's helper gets the token of the moment, never the renewal key, and no agent sees either. When the tool refuses the token, the helper asks Aere for the next one and sends the request again, once. Aere renews one at a time for each tool: a service gives a renewal key out once, so two renewals at once would end the sign-in. When the service says the sign-in is over, the agent is told that the person has to sign in again, and the row asks for it. When it only can't be reached, the agent is told to try again later, and the person stays signed in. The chat goes on either way.

**When the tool wants more** than the person allowed (403, `insufficient_scope`), the row says "Sign in again to allow what it needs". The next page asks for what was allowed and what is missing.

## Where things are

| What | Where |
|---|---|
| The sign-in: token, renewal key, Aere's id at the service | the login Keychain, an item of its own beside the tool's keys (`ProjectToolKeyPart.signIn`) |
| That there is one, or that one is wanted | `tools.json` (`ProjectTool.SignIn`), with no part of it |

**Sign Out** takes it out of the Keychain, and tells the service when it has a way to be told (RFC 7009). It first waits for a renewal that is under way, so none comes back afterwards. When the Keychain is locked, it says so and nothing changes.

## Rules

- A page opens only when the person presses Sign In. No agent can start a sign-in, and a tool that wants one in the middle of a chat opens nothing.
- A token goes to the address the person signed in to, and to no other: not after an edit, an update of its plugin, or a redirect to another site.
- Tokens are never written to a file, a log, a command line, an accessibility value or an error sentence. `ProjectToolAccount` prints as its host only.
- A key the person typed as `Authorization` wins: a sign-in the tool had goes.

## Limits

The specification's newer way for an app to say who it is, an address with its description (Client ID Metadata Documents), isn't built: it needs a page of Aere's on the web. A service that takes only that can't be signed in to yet. **Move Here** can't take over a tool that wants a sign-in, because the agent's sign-in stays the agent's; the card says to add it with Set Up a Tool… instead.

## Tests

`ProjectSignInUnitTests` (what a tool may say, which addresses are allowed, what the page and the service are asked, where a sign-in is kept, when it goes, the rows) and `AgentPaneE2ETests+ProjectSignIn` (a small service in the test's server: the card, the page in a tab, the real helper with a token that runs out, Sign Out, giving up, a second project). `ProjectToolSignIn.testSignIn` stands in for the page, `testRenewal` for the service that renews.
