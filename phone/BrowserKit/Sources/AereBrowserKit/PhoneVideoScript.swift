//
//  PhoneVideoScript.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) A video goes on in iOS's small window when the person leaves its tab, and comes back into the page with it. This script, in
//  every frame of a page, says whether there is one, and sends it there when the app asks. Only the app asks, after a press of the person's.
//

public enum PhoneVideoScript {
    public static let name = "aereVideo"

    /// What a frame says of its videos. (`none` isn't kept.)
    public enum State: String, Sendable {
        /// It plays without a sound, as many do that nobody asked for: only the menu offers it.
        case silent
        case heard
        /// In the small window.
        case small

        /// One page has many frames: what matters most.
        public static func most(_ states: some Sequence<State>) -> State? {
            let all = Set(states)
            return [.small, .heard, .silent].first(where: all.contains)
        }
    }

    /// Says `{ id, state }`, and `isBack` when the window gave the video back though the app didn't ask and it goes on playing.
    /// The app calls `aereVideo.shrink()` and `aereVideo.grow()`.
    public static let source = #"""
    (() => {
      if (typeof window.aereVideo?.shrink === "function") return;
      const id = crypto.getRandomValues(new Uint32Array(2)).join("-");
      let said = "none", smallSince = 0, isGrowing = false;
      const say = more => window.webkit.messageHandlers.aereVideo.postMessage({ id, state: said, ...more });

      const isSmall = video => video.webkitPresentationMode === "picture-in-picture";
      const isHeard = video => !video.muted && video.volume > 0 && video.audioTracks?.length !== 0;
      /** One that plays, that is more than an ornament, and whose site allows it. */
      const canShrink = video => !video.paused && !video.ended && video.videoWidth > 0 && !video.hasAttribute("disablepictureinpicture")
        && video.getBoundingClientRect().width >= 160 && video.webkitSupportsPresentationMode?.("picture-in-picture") === true;
      /** All that began to play. In the small window one goes on that the page took away. */
      const videos = new Set();
      function pick() {
        const all = [...videos].filter(canShrink);
        return all.find(isHeard) ?? all[0] ?? null;
      }
      function look() {
        for (const video of videos) if (!video.isConnected && !isSmall(video)) videos.delete(video);
        const small = [...videos].some(isSmall), video = small ? null : pick();
        const state = small ? "small" : !video ? "none" : isHeard(video) ? "heard" : "silent";
        if (state === said) return;
        said = state;
        say();
      }
      function turned(event) {
        const video = event.target, isBack = smallSince > 0 && performance.now() - smallSince > 1500 && !isGrowing && !isSmall(video);
        // (Less than that, and iOS didn't take it.)
        smallSince = isSmall(video) ? performance.now() : 0;
        look();
        // (Closed instead of given back, it is paused a moment later.)
        if (isBack) setTimeout(() => { if (!video.paused && !isSmall(video)) say({ isBack: true }); }, 400);
      }
      // (Its events don't bubble, but this one passes the document on its way down.)
      document.addEventListener("playing", event => {
        const video = event.target;
        if (!(video instanceof HTMLVideoElement)) return;
        videos.add(video);
        for (const name of ["playing", "pause", "ended", "emptied", "volumechange", "resize"]) video.addEventListener(name, look);
        video.addEventListener("webkitpresentationmodechanged", turned);
        look();
      }, true);
      window.addEventListener("pagehide", () => { if (said !== "none") { said = "none"; say(); } });
      window.addEventListener("pageshow", look);

      window.aereVideo = {
        shrink() {
          isGrowing = false;
          look();
          pick()?.webkitSetPresentationMode("picture-in-picture");
        },
        /** WebKit takes no other word while the window is still opening, so it is asked until it does. */
        async grow() {
          if (isGrowing) return;
          isGrowing = true;
          for (let turn = 0; turn < 20 && isGrowing; turn++) {
            const video = [...videos].find(isSmall);
            if (!video) break;
            video.webkitSetPresentationMode("inline");
            await new Promise(done => setTimeout(done, 200));
          }
          isGrowing = false;
          look();
        },
      };
    })();
    """#
}
