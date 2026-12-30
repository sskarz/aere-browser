# SwiftTerm, a copy

[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.21.0 (commit `222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5`), MIT, `LICENSE`. It draws the terminals of the Mac app and of Aere Agents on iPhone.

A copy, not a package from the web: its own package file brings a build plugin, a benchmark tool and their packages along, and the apps need only the view.

**Left out:** `LocalProcess.swift`, `Pty.swift`, `HeadlessTerminal.swift`, `Mac/MacLocalTerminalView.swift` (Aere starts shells itself, `Aere AgentKit/Terminal/`), the documentation, and `Apple/Metal/Shaders.metal` (drawn with Core Graphics; the shaders would need Xcode's Metal toolchain).

**Added:** `Package.swift` and `Sources/SwiftTerm/BuildInfo.swift`, and `NoPictures.swift`: a terminal in Aere takes no pictures, because a few bytes can be a picture of many megabytes. For it `EscapeSequenceParser.dispatchDcs` makes a `SixelDcsHandler` only where sixel is on. And `Terminal.cmdEraseInDisplay` tells the view when `clear` took the lines above away (two lines, "(Aere)"): on iPhone the terminal was blank after it. Nothing else is changed. What Aere wants otherwise is in its own subclass and delegate (`TerminalScreenView` on the Mac, `TerminalScreen` on iPhone): which links open, what may reach the clipboard, how pasted text is cleaned.

**A newer version:** copy `Sources/SwiftTerm` over, take the same files out, put those lines back, change the version here, in `BuildInfo.swift` and in `THIRD_PARTY_NOTICES.md`. Look again at what a program in the terminal can ask of the app: pictures (`NoPictures.swift`; also from files, `KittyGraphicsConfiguration.localMediaPolicy`, empty), the clipboard (`clipboardRead`, `clipboardCopy`), links.
