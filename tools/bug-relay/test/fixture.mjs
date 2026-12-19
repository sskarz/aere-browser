// A whole crash report as the app sends it.
export const crash = () => ({
  schema: 1,
  kind: 'crash',
  fingerprint: '0123456789abcdef',
  summary: 'EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)',
  description: 'I switched Spaces and it closed',
  app: { version: '1.0.0', build: '991', flavor: 'release' },
  system: { macOS: '27.2 (27C55)', model: 'Mac14,3', arch: 'arm64', memoryGB: 16, cpuCores: 8, displays: 2, lowPower: false, thermal: 'nominal' },
  state: { windows: 2, tabs: 23, contentBlocking: true, tabSleep: 'normal' },
  problem: {
    type: 'EXC_BREAKPOINT', signal: 'SIGTRAP', thread: 'main',
    messages: ['Fatal error: Unexpectedly found nil while unwrapping an Optional value'],
    frames: ['0  Aere Browser  BrowserWindowController.performSwitch(to:) + 120'],
  },
});
