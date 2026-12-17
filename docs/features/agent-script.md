# `aere script`: several browser steps in one call

Step 1 of the lean agent tools plan (2026-12-17, build plan "Aere's agent tools, Ardia-style"). An agent writes a short JavaScript script; the `aere` helper runs it and only what the script prints or returns comes back. A task that took five tool calls (navigate, read, click, read, check) can be one, and the page text the script reads but doesn't print never enters the agent's context.

```sh
aere script - <<'JS'
aere.navigate("https://example.com/login");
aere.fill({t2: "me@example.com"});
const after = aere.click("b7");
return after.split("\n")[0];
JS
```

## How it works

- **Where it runs:** in the helper process, with JavaScriptCore (`aere/HelperScript.swift`). The script has no page access of its own: the only way out is the `aere` object, whose calls are the command-line words (`aere.click("b7")` = `aere click b7`). A call becomes one line `{"argv":[…],"files":{…}}` on the socket and Aere answers it exactly like `aere <command>` (`AgentBridgeCLI.run`), so safety, consent, grants and the audit log are unchanged.
- **One connection per script** (wire mode `"script"`, `AgentBridgeServer`): calls run one at a time, in order. With a Connect key they use that key's command-line session (the same one `aere <command>` uses). Without a key the script gets a session of its own (`cli-script:<uuid>`): one consent card for the whole script (named "<program> (aere script)", so the user can tell it covers more than one command), closed when the script ends, also when the helper is killed while a call runs. Its agent tabs stay in the Agents window as ordinary tabs, as with a key-less `aere navigate` (only Agent pane chat pages close with their session). Chat keys stay MCP-only for now.
- **The helper connects at the first call**, so a script that never calls `aere` needs no Aere.
- **Calls are synchronous** (each blocks until Aere answers), so `await` is optional; awaiting a plain value works. There are no timers.

## The `aere` object

`navigate`/`goto`, `read`, `find`, `click`, `type`, `fill`, `select`, `key`, `scroll`, `wait`, `tabs`, `screenshot`, `console`, `network`, `inspect`, `run`, `batch`, `browser`, `page`, `history`, `handoff`, `close`. Positional arguments as on the command line; a last plain object is the options (`{tab: "t1"}`, `{submit: true}`, `{mode: "text"}`, `{amount: 2}`, `{timeout: 5}`, `{out: "shot.png"}`, `{json: true}`; camelCase becomes `--kebab-case`). `fill` takes `{ref: value}`; `run` takes the code; `batch` takes the steps array.

Each call returns the command's text (`{json: true}`: the parsed JSON). A failed call throws an `Error` with `.exitCode` (1 tool error, 2 not allowed, 3 Aere unreachable, 64 usage) and `.code` (`staleRef`, `notAllowed`, …); a usage error's message is just its first line.

## Output and exit codes

- `print(...)` / `console.log(...)` lines, then the returned value (strings as they are, anything else as JSON), at most 20,000 characters (the rest is cut with a note). All of it goes to stdout inside one `<untrusted nonce="…">` fence, since it carries page text.
- Exit 0 when the script finished. An uncaught error: `Script failed at line N: <message>` on stderr, exit = the error's `.exitCode` (default 1); what was printed before still comes back. Syntax errors name the line. An error the script threw itself (not one an `aere` call threw) may carry page text, so its message is fenced too (`Script failed at line N:` then the fence).
- Aere ending the connection mid-script (Agents turned off, a protocol error) fails the running call and every later one with exit 3, or 2 for `notAllowed` / `agentsOff` error lines. A call larger than 8 MiB once encoded is refused in the helper (exit 64) before it is sent.
- `--timeout S` (default 90, at most 600): the script is stopped, `Script stopped after S s (--timeout).`, exit 1. A script waiting on a consent card counts toward it.
- `aere script` without a script, or an unknown option: usage, exit 64.

## Not done here

The skill text and the 2-tool MCP (`browser_script` + `browser_act`) come in the next steps; this PR adds the runner only.

Found in the play-test, for the skill text (step 3): a click on a link to another site returns at once with "navigation to … needs the user's OK", so a later `aere.read()` in the same script still reads the old page; and a grant for a site doesn't cover its redirect to another host (iana.org to www.iana.org), so scripts should `navigate` to the final address. Making `click` wait for the site card in a script is an option.

## Tests

`AgentBridgeE2ETests+Script.swift`: several steps in one script (keyed session, no card, page text not leaked), same session as plain commands, caught and uncaught failures with line numbers, usage error (no driver call), syntax error, `--timeout`, `--json`, screenshot to a file, stdin, no Aere needed / Aere unreachable (exit 3); without a key one card for the whole script and its session closed after, Deny = exit 2.
