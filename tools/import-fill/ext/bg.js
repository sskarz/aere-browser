// Aere import fill (test profiles only; see ../README.md). fill-chromium.mjs calls self.fill(plan) over CDP.
// Every step runs through the browser's own extension APIs, so the browser writes its own files. A step a browser
// doesn't support (Vivaldi and tab groups, say) is reported, not fatal.
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function loaded(tabId, timeout = 20000) {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    const tab = await chrome.tabs.get(tabId).catch(() => null);
    if (!tab || tab.status === 'complete') return;
    await sleep(250);
  }
}

async function addBookmarks(parentId, nodes, report) {
  for (const node of nodes) {
    try {
      if (node.children) {
        const folder = await chrome.bookmarks.create({ parentId, title: node.title });
        await addBookmarks(folder.id, node.children, report);
      } else {
        await chrome.bookmarks.create({ parentId, title: node.title, url: node.url });
      }
    } catch (e) {
      report.push(`bookmark ${node.title}: ${e.message}`);
    }
  }
}

self.fill = async (plan) => {
  const report = [];
  const [bar, other] = (await chrome.bookmarks.getTree())[0].children;
  await addBookmarks(bar.id, plan.bookmarks, report);
  if (other) await addBookmarks(other.id, plan.otherBookmarks, report);

  // History: real visits, one tab, one page after another.
  const visitor = await chrome.tabs.create({ url: 'about:blank', active: false });
  for (const url of plan.history) {
    await chrome.tabs.update(visitor.id, { url });
    await loaded(visitor.id);
    await sleep(500);
  }
  await chrome.tabs.remove(visitor.id);

  // Windows, tabs, pins, groups, a tab that went back, a closed tab.
  const firstWindow = await chrome.windows.getLastFocused();
  const blanks = (await chrome.tabs.query({ windowId: firstWindow.id })).map((t) => t.id);
  for (const [index, window] of plan.windows.entries()) {
    const windowId = index === 0 ? firstWindow.id : (await chrome.windows.create({ focused: false })).id;
    const extraBlanks = index === 0 ? [] : (await chrome.tabs.query({ windowId })).map((t) => t.id);
    const groups = new Map();
    for (const spec of window.tabs) {
      const tab = await chrome.tabs.create({ windowId, url: spec.url, active: false });
      await loaded(tab.id);
      if (spec.then) {
        await chrome.tabs.update(tab.id, { url: spec.then });
        await loaded(tab.id);
        await sleep(800);
        if (spec.back) {
          await chrome.tabs.goBack(tab.id).catch((e) => report.push(`back: ${e.message}`));
          await loaded(tab.id);
        }
      }
      if (spec.pinned) await chrome.tabs.update(tab.id, { pinned: true });
      if (spec.group !== undefined) {
        try {
          if (groups.has(spec.group)) {
            await chrome.tabs.group({ groupId: groups.get(spec.group), tabIds: [tab.id] });
          } else {
            const groupId = await chrome.tabs.group({ tabIds: [tab.id], createProperties: { windowId } });
            groups.set(spec.group, groupId);
            if (spec.group) await chrome.tabGroups.update(groupId, { title: spec.group, color: 'blue' });
          }
        } catch (e) {
          report.push(`group ${spec.group}: ${e.message}`);
        }
      }
      if (spec.close) {
        await sleep(1000);
        await chrome.tabs.remove(tab.id);
      }
    }
    for (const id of extraBlanks) await chrome.tabs.remove(id).catch(() => {});
  }
  for (const id of blanks) await chrome.tabs.remove(id).catch(() => {});

  // A pop-up window, which an import leaves out.
  await chrome.windows.create({ url: 'https://www.nasa.gov/', type: 'popup', focused: false })
    .catch((e) => report.push(`popup: ${e.message}`));
  await sleep(3000);

  const tabs = (await chrome.tabs.query({})).map((t) => ({
    window: t.windowId, index: t.index, pinned: t.pinned, group: t.groupId, url: t.url, title: t.title,
  }));
  const groupTitles = chrome.tabGroups
    ? (await chrome.tabGroups.query({}).catch(() => [])).map((g) => ({ id: g.id, title: g.title }))
    : [];
  return { report, tabs, groupTitles };
};
