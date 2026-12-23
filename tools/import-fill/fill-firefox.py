#!/usr/bin/env python3
"""Fills a TEST profile of Firefox (or Zen) for Aere's import checks (see README.md).

    python3 fill-firefox.py <Firefox.app or binary> <test home> [plan.json] [--zen]

Makes a fresh profile under <test home>/Library/Application Support/Firefox (Zen: .../zen) with profiles.ini and
installs.ini, the way Firefox lays them out, launches the browser on it with Marionette, and fills it through
Firefox's own privileged APIs (PlacesUtils for bookmarks, keywords and backdated history, gBrowser for windows, pinned
tabs, tab groups and a saved group, the login manager for FAKE logins). Prints what the browser reports it has open
as JSON, then quits it normally so it writes sessionstore.jsonlz4. Standard library only.
"""
import atexit, json, os, plistlib, socket, subprocess, sys, time

args = [a for a in sys.argv[1:] if not a.startswith('--')]
zen = '--zen' in sys.argv
if len(args) < 2:
    sys.exit(__doc__)
app, home = args[0], os.path.abspath(args[1])
plan = json.load(open(args[2] if len(args) > 2 else os.path.join(os.path.dirname(__file__), 'plan.json')))
if not home.startswith('/tmp/'):
    sys.exit('refusing: the test home must be under /tmp (never a real profile)')

if app.endswith('.app'):
    info = plistlib.load(open(os.path.join(app, 'Contents/Info.plist'), 'rb'))
    binary = os.path.join(app, 'Contents/MacOS', info['CFBundleExecutable'])
else:
    binary = app
root = os.path.join(home, 'Library/Application Support', 'zen' if zen else 'Firefox')
name = 'aerefill.default-release'
profile = os.path.join(root, 'Profiles', name)
os.makedirs(profile, exist_ok=True)
with open(os.path.join(root, 'profiles.ini'), 'w') as f:
    f.write(f'[Install6C2E5D1B42B07A1D]\nDefault=Profiles/{name}\nLocked=1\n\n'
            f'[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/{name}\nDefault=1\n\n'
            '[General]\nStartWithLastProfile=1\nVersion=2\n')
with open(os.path.join(root, 'installs.ini'), 'w') as f:
    f.write(f'[6C2E5D1B42B07A1D]\nDefault=Profiles/{name}\nLocked=1\n')
port = 2828 + (os.getpid() % 1000)
with open(os.path.join(profile, 'user.js'), 'w') as f:
    for key, value in {
        'marionette.port': port, 'browser.shell.checkDefaultBrowser': False, 'browser.startup.page': 3,
        'datareporting.policy.dataSubmissionEnabled': False, 'toolkit.telemetry.reportingpolicy.firstRun': False,
        'browser.aboutwelcome.enabled': False, 'trailhead.firstrun.didSeeAboutWelcome': True,
        'browser.tabs.groups.enabled': True, 'signon.rememberSignons': True,
        'browser.warnOnQuit': False, 'dom.disable_beforeunload': True, 'browser.tabs.warnOnClose': False, 'browser.tabs.warnOnCloseOtherTabs': False,
        'app.update.auto': False, 'app.update.enabled': False,
    }.items():
        f.write(f'user_pref({json.dumps(key)}, {json.dumps(value)});\n')

proc = subprocess.Popen([binary, '-profile', profile, '-no-remote', '-marionette', '-remote-allow-system-access'],
                        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env={
                            **os.environ,
                            # Newer builds (Zen 1.27) read this instead of -remote-allow-system-access.
                            'MOZ_REMOTE_ALLOW_SYSTEM_ACCESS': '1',
                            # macOS: the browser's own home is the test home too, so it never makes or reads the real
                            # ~/Library/Application Support/Firefox (and doesn't quit when macOS refuses it that folder).
                            'CFFIXED_USER_HOME': home,
                        })
atexit.register(lambda: proc.poll() is None and proc.kill())  # a failed fill never leaves the browser running


class Marionette:
    def __init__(self, port):
        for _ in range(120):
            try:
                self.sock = socket.create_connection(('127.0.0.1', port), timeout=600)
                break
            except OSError:
                time.sleep(0.5)
        else:
            proc.kill()
            sys.exit('Firefox never opened Marionette: ' + proc.stderr.read(4000).decode(errors='replace'))
        self.buffer = b''
        self.id = 0
        self.read()  # hello

    def read(self):
        while b':' not in self.buffer:
            self.buffer += self.sock.recv(65536)
        length, rest = self.buffer.split(b':', 1)
        length = int(length)
        while len(rest) < length:
            rest += self.sock.recv(65536)
        self.buffer = rest[length:]
        return json.loads(rest[:length])

    def call(self, command, params=None):
        self.id += 1
        body = json.dumps([0, self.id, command, params or {}]).encode()
        self.sock.sendall(str(len(body)).encode() + b':' + body)
        while True:
            reply = self.read()
            if reply[0] == 1 and reply[1] == self.id:
                if reply[2]:
                    raise RuntimeError(f'{command}: {reply[2]}')
                return reply[3]


FILL = r'''
const [plan, zen, exportTo] = arguments;
const report = [];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const win = Services.wm.getMostRecentWindow('navigator:browser');
const { PlacesUtils } = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs');
const system = Services.scriptSecurityManager.getSystemPrincipal();
async function step(name, work) { try { await work(); } catch (e) { report.push(`${name}: ${e}`); } }

function tree(nodes) {
  return nodes.map((n) => n.children ? { title: n.title, type: PlacesUtils.bookmarks.TYPE_FOLDER, children: tree(n.children) }
                                     : { title: n.title, url: n.url });
}
await step('bookmarks', () => PlacesUtils.bookmarks.insertTree({ guid: PlacesUtils.bookmarks.toolbarGuid, children: tree(plan.bookmarks) }));
await step('other bookmarks', () => PlacesUtils.bookmarks.insertTree({ guid: PlacesUtils.bookmarks.unfiledGuid, children: tree(plan.otherBookmarks) }));
for (const b of plan.bookmarks.filter((b) => b.keyword)) {
  await step('keyword', () => PlacesUtils.keywords.insert({ keyword: b.keyword, url: b.url }));
}
await step('old history', () => PlacesUtils.history.insertMany(plan.oldHistory.map((h) => ({
  url: h.url, visits: [{ date: new Date(Date.now() - h.daysAgo * 86400000), transition: PlacesUtils.history.TRANSITIONS.TYPED }],
}))));

const loaded = async (browser) => { for (let i = 0; i < 80 && browser.webProgress?.isLoadingDocument; i++) await sleep(250); await sleep(400); };
const visitor = win.gBrowser.addTab('about:blank', { triggeringPrincipal: system });
for (const url of plan.history) {
  await step(`visit ${url}`, async () => {
    visitor.linkedBrowser.fixupAndLoadURIString(url, { triggeringPrincipal: system });
    await sleep(800); await loaded(visitor.linkedBrowser);
  });
}
win.gBrowser.removeTab(visitor);

for (const l of plan.logins) {
  await step(`login ${l.url}`, () => {
    // Components.Constructor fails in Marionette's sandbox (NS_ERROR_XPC_UNEXPECTED).
    const info = Cc['@mozilla.org/login-manager/loginInfo;1'].createInstance(Ci.nsILoginInfo);
    info.init(l.url, l.url, null, l.username, l.password, '', '');
    return Services.logins.addLoginAsync(info);
  });
}

if (exportTo) {
  await step('export logins', async () => {
    const { LoginExport } = ChromeUtils.importESModule('resource://gre/modules/LoginExport.sys.mjs');
    await LoginExport.exportAsCSV(exportTo);
  });
}
if (zen && win.gZenWorkspaces) {
  await win.gZenWorkspaces.promiseInitialized;
  await step('zen workspace', async () => {
    const ws = win.gZenWorkspaces;
    report.push(`zen workspaces API: ${Object.getOwnPropertyNames(Object.getPrototypeOf(ws)).filter((n) => /workspace/i.test(n)).join(', ')}`);
    if (typeof ws.createAndSaveWorkspace === 'function') await ws.createAndSaveWorkspace('Research space');
  });
}

const windows = [];
// Zen's windows mirror each other's tabs: one window there.
for (const [index, spec] of (zen ? plan.windows.slice(0, 1) : plan.windows).entries()) {
  let w = win;
  if (index > 0) {
    w = win.OpenBrowserWindow();
    await new Promise((r) => w.addEventListener('load', r, { once: true }));
    await sleep(1500);
  }
  const blanks = [...w.gBrowser.tabs];
  const groups = new Map();
  for (const t of spec.tabs) {
    const tab = w.gBrowser.addTab(t.url, { triggeringPrincipal: system, userContextId: t.container ?? 0 });
    await sleep(800); await loaded(tab.linkedBrowser);
    if (t.then) {
      tab.linkedBrowser.fixupAndLoadURIString(t.then, { triggeringPrincipal: system });
      await sleep(1200); await loaded(tab.linkedBrowser);
      if (t.back) { tab.linkedBrowser.goBack(); await sleep(1200); await loaded(tab.linkedBrowser); }
    }
    if (t.pinned) w.gBrowser.pinTab(tab);
    if (t.group !== undefined && zen) {  // Zen has pinned folders instead of tab groups
      await step(`zen folder ${t.group}`, async () => {
        const folder = groups.get(t.group);
        if (folder) { w.gBrowser.pinTab(tab); folder.addTabs([tab]); }
        else groups.set(t.group, w.gZenFolders.createFolder([tab], { label: t.group || 'Unnamed', renameFolder: false }));
      });
    } else if (t.group !== undefined) {
      await step(`group ${t.group}`, async () => {
        const group = groups.get(t.group);
        if (group?.addTabs) group.addTabs([tab]);  // Firefox 162 has no gBrowser.moveTabToGroup
        else if (group) w.gBrowser.moveTabToGroup(tab, group);
        else groups.set(t.group, w.gBrowser.addTabGroup([tab], { label: t.group, color: 'blue' }));
      });
    }
    if (t.close) { await sleep(800); w.gBrowser.removeTab(tab); }
  }
  // Not in Zen: closing its special blank tab leaves a tab with no browser, and Zen can then neither save nor quit.
  if (!zen) for (const b of blanks) if (w.gBrowser.tabs.length > 1) w.gBrowser.removeTab(b);
  windows.push(w);
}
if (zen) {
  await step('zen essential', async () => {
    const tab = win.gBrowser.addTab(plan.savedGroup.tabs[0], { triggeringPrincipal: system });
    await sleep(800); await loaded(tab.linkedBrowser);
    win.gZenPinnedTabManager.addToEssentials(tab);
  });
} else if (plan.savedGroup) {
  await step('saved group', async () => {
    const tabs = [];
    for (const url of plan.savedGroup.tabs) { const t = win.gBrowser.addTab(url, { triggeringPrincipal: system }); tabs.push(t); }
    await sleep(3000);
    const group = win.gBrowser.addTabGroup(tabs, { label: plan.savedGroup.title, color: 'green' });
    await sleep(500);
    if (typeof group.save === 'function') group.save(); else SessionStore.addSavedTabGroup?.(group);
    await win.gBrowser.removeTabGroup(group, { isUserTriggered: false });
  });
}
await sleep(3000);
const open = [];
for (const w of Services.wm.getEnumerator('navigator:browser')) {
  for (const t of w.gBrowser.tabs) {
    if (!t.linkedBrowser) continue;  // Zen's empty placeholder tab
    open.push({ pinned: t.pinned, essential: t.hasAttribute('zen-essential') || undefined, group: t.group?.label ?? null, url: t.linkedBrowser.currentURI.spec, title: t.label,
                container: t.userContextId, workspace: t.getAttribute('zen-workspace-id') ?? undefined });
  }
}
let saved = [];
try { saved = SessionStore.getSavedTabGroups().map((g) => ({ name: g.name, tabs: g.tabs.length })); } catch (e) { report.push(`saved groups: ${e}`); }
let zenWorkspaces;
if (zen) await step('zen workspaces', async () => {
  const list = win.gZenWorkspaces.getWorkspaces?.() ?? (await win.gZenWorkspaces._workspaces?.())?.workspaces;
  zenWorkspaces = list?.map((s) => ({ uuid: s.uuid, name: s.name })) ?? 'unknown API';
});
return { report, open, saved, zenWorkspaces };
'''

m = Marionette(port)
m.call('WebDriver:NewSession', {'capabilities': {'alwaysMatch': {'acceptInsecureCerts': True}}})
m.call('Marionette:SetContext', {'value': 'chrome'})
m.call('WebDriver:SetTimeouts', {'script': 900000})
result = m.call('WebDriver:ExecuteScript', {'script': 'return (async () => {' + FILL + '})();', 'args': [plan, zen, os.path.join(home, ('zen' if zen else 'firefox') + '-logins-export.csv')]})
print(json.dumps(result.get('value', result), indent=2, ensure_ascii=False), flush=True)
time.sleep(3)
try:
    m.call('Marionette:Quit', {'flags': ['eAttemptQuit']})
except Exception as e:  # the socket closes as Firefox quits
    print(f'quit: {e}', file=sys.stderr)
proc.wait(timeout=60)
for rel in ['sessionstore.jsonlz4', 'sessionstore-backups/recovery.jsonlz4', 'places.sqlite', 'logins.json', 'search.json.mozlz4']:
    path = os.path.join(profile, rel)
    print(f'{rel}: {os.path.getsize(path) if os.path.exists(path) else "missing"}', file=sys.stderr)
