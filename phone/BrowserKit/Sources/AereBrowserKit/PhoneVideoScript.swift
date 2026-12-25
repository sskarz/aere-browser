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
      let said = "none", isAsked = false, smallSince = 0;
      const say = more => window.webkit.messageHandlers.aereVideo.postMessage({ id, state: said, ...more });

      const isSmall = video => video.webkitPresentationMode === "picture-in-picture";
      const isHeard = video => !video.muted && video.volume > 0;
      /** One that plays, that is more than an ornament, and whose site allows it. */
      const canShrink = video => !video.paused && !video.ended && video.videoWidth > 0 && !video.hasAttribute("disablepictureinpicture")
        && video.getBoundingClientRect().width >= 160 && video.webkitSupportsPresentationMode?.("picture-in-picture") === true;
      const videos = () => [...document.querySelectorAll("video")];
      function pick() {
        const all = videos().filter(canShrink);
        return all.find(isHeard) ?? all[0] ?? null;
      }
      function look() {
        const small = videos().some(isSmall), video = small ? null : pick();
        const state = small ? "small" : !video ? "none" : isHeard(video) ? "heard" : "silent";
        if (state === said) return;
        said = state;
        say();
      }
      // (Their events don't bubble, but they do pass the document on their way down.)
      for (const event of ["playing", "pause", "ended", "emptied", "volumechange", "resize"]) document.addEventListener(event, look, true);
      document.addEventListener("webkitpresentationmodechanged", event => {
        const video = event.target, isBack = smallSince > 0 && performance.now() - smallSince > 1500 && !isAsked && !isSmall(video);
        // (Less than that, and iOS didn't take it.)
        smallSince = isSmall(video) ? performance.now() : 0;
        isAsked = false;
        look();
        // (Closed instead of given back, it is paused a moment later.)
        if (isBack) setTimeout(() => { if (!video.paused && !isSmall(video)) say({ isBack: true }); }, 400);
      }, true);
      window.addEventListener("pagehide", () => { if (said !== "none") { said = "none"; say(); } });
      window.addEventListener("pageshow", look);

      window.aereVideo = {
        shrink() { pick()?.webkitSetPresentationMode("picture-in-picture"); },
        grow() {
          const video = videos().find(isSmall);
          if (!video) return;
          isAsked = true;
          video.webkitSetPresentationMode("inline");
        },
      };
    })();
    """#
}
