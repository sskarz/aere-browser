# UI fix: the page must fit its card (lesson #380)

## Report
Sidebar collapsed: the card spans the window but the page renders in the left part only (blank paper to the right).
Sidebar shown: the page is wider than the card (right edge, e.g. a Sign up button, cut off). Easel: same suspicion.

## Root cause
`BrowserRootView.setSidebarCollapsed(_, animated: true)` (what the real app uses; tests skip it) runs
`layoutSubtreeIfNeeded()` inside `NSAnimationContext` with `allowsImplicitAnimation = true`. `WebViewHostContainerView`
then set `clipView.frame`, `primaryPane.frame`, `splitView.frame` and the Easel frame inside that group. A frame
set on a layer-backed child under implicit animation is not visible through `frame` until the animation ends, and
never ends in an occluded window, so the second assignment (`primaryPane.frame = clipView.bounds`) read the stale
`clipView.bounds`. The pane, and so the WKWebView, kept the size of the previous layout (one state behind): WebKit's
viewport was the old width. Repeated sets retargeted the animation, so it also stayed stale after the animation time.

## Fix
`WebViewHostContainerView.layoutCard()` assigns every inner frame (edges, clip, outline, drop zone, page pane,
split view, Easel) inside an `NSAnimationContext` group with `allowsImplicitAnimation = false`, `duration = 0`, so
children always take their final frame at once and WebKit is told the real viewport once. It runs from `layout()`
and from an override of `setFrameSize`, so the card does not depend on AppKit's deferred layout pass. The card
itself still slides with the sidebar animation.

## Tests (`PageFitSmokeE2ETests`, 4)
Each check requires: web view frame == its pane bounds == the card's page rect (window coordinates); the page's
`innerWidth/innerHeight` == the web view's size; a right-aligned fixed element's right edge and a full-width bar's
width == the viewport width. Cases: animated collapse/expand (the real path), non-animated, window resize
bigger/smaller, collapse then resize, compact mode on/off, Split View (two panes, collapse, expand, unsplit), and the
Easel canvas filling the card after resize and collapse. Before the fix all four failed (page 920 px wide in a
1166 px card). Related classes (BrowserShell, SplitView, SplitLayouts, SidebarLayout, Easels, EaselsM15b): 32 pass.

## Not verified
Real on-screen animation on a visible window (tests run in an ordered-back window); the owner's installed Release build.
