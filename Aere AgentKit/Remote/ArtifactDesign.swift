//
//  ArtifactDesign.swift
//  AereAgentKit
//
//  A design (docs/features/designs.md): frames, each an HTML page of its own, on one canvas. Its design.json says where they stand, and holds
//  the person's notes and lines and the agent's dials. The canvas that draws it (Artifacts/Canvas/canvas-design.js) reads the file by the
//  same rules; both are held to Canvas/design-cases.json. Slides are a design too, whose frames are all alike and stand in their order.
//
//  An agent writes design.json, so nothing in it is trusted: `init(reading:)` keeps only what can be drawn, and never fails.
//

import Foundation

nonisolated public struct ArtifactDesign: Equatable, Sendable {
    public static let file = "design.json"
    public static let gap = 96.0
    /// How large a slide is. (PowerPoint's own shape.)
    public static let slide = (width: 1_280.0, height: 720.0)

    nonisolated enum Most {
        static let frames = 40, pages = 24, covers = 24, notes = 100, lines = 400, points = 4_000, dials = 24, options = 12, name = 60, words = 2_000, bytes = 4_000_000
        static let side = 20_000.0, place = 200_000.0
    }

    public struct Frame: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// The page in it: "page.html", "screens/pay.html".
        public var file: String
        public var width: Double
        public var x: Double
        public var y: Double
        /// Nil: as tall as its page.
        public var height: Double?
        /// Optional tab/page this frame belongs to (e.g. "Mac", "iPhone", "Rust").
        public var page: String?
        /// Optional states/surfaces this frame covers (e.g. `["Duo open", "Duo cover"]`).
        public var covers: [String]?
        /// Its page isn't there yet, and nobody gave it a width: design.json goes on without one, so that the page can still say it.
        public var awaitsWidth = false
        /// Nobody gave it a place, and it stands beside one that awaits its width: design.json goes on without one, so that they don't overlap.
        public var awaitsPlace = false

        public init(id: String, name: String, file: String, width: Double, x: Double, y: Double, height: Double? = nil, page: String? = nil, covers: [String]? = nil, awaitsWidth: Bool = false, awaitsPlace: Bool = false) {
            self.id = id
            self.name = name
            self.file = file
            self.width = width
            self.x = x
            self.y = y
            self.height = height
            self.page = page
            self.covers = covers
            self.awaitsWidth = awaitsWidth
            self.awaitsPlace = awaitsPlace
        }
    }

    /// A group of two or more frames whose bounding boxes overlap on the same page/canvas.
    public struct FrameOverlap: Equatable, Sendable {
        /// Nil when the design has fewer than two page tabs (default canvas).
        public var page: String?
        /// Overlapping frame files in deterministic sorted order.
        public var files: [String]
        /// Shared `(x, y)` origin when every frame in this group sits at the exact same position.
        public var x: Double?
        public var y: Double?

        public init(page: String?, files: [String], x: Double? = nil, y: Double? = nil) {
            self.page = page
            self.files = files
            self.x = x
            self.y = y
        }
    }

    public struct Note: Equatable, Sendable, Identifiable {
        public var id: String
        public var x: Double, y: Double, width: Double, height: Double
        public var text: String
    }

    public struct Line: Equatable, Sendable, Identifiable {
        public var id: String
        /// x, y, x, y…
        public var points: [Double]
    }

    /// Something the agent made adjustable in this design.
    public struct Dial: Equatable, Sendable, Identifiable {
        public enum Kind: Equatable, Sendable {
            case color(String, options: [String])
            case range(Double, min: Double, max: Double, step: Double, unit: String)
            case toggle(Bool)
            case choice(String, options: [String])
        }
        public var id: String
        public var name: String
        public var kind: Kind
    }

    public var isSlides = false
    /// Optional ordered canvas page tabs (e.g. `["Mac", "iPhone", "Rust"]`). Empty for legacy single-canvas designs.
    public var pages: [String] = []
    public var frames: [Frame] = []
    public var notes: [Note] = []
    public var lines: [Line] = []
    public var dials: [Dial] = []

    /// True when the design defines at least two page tabs.
    public var showsPageTabs: Bool { pages.count >= 2 }

    /// Deterministic tab assignment for `frame` when the design has at least two page tabs.
    /// Unassigned or out-of-range page labels fall back to `pages[0]` so no frame is ever hidden.
    public func page(of frame: Frame) -> String? {
        guard showsPageTabs else { return nil }
        if let assigned = frame.page, pages.contains(assigned) { return assigned }
        return pages.first
    }

    /// Frames belonging to `page`, or all frames when the design has fewer than two page tabs or `page` is nil.
    public func frames(on page: String?) -> [Frame] {
        guard showsPageTabs, let page else { return frames }
        return frames.filter { self.page(of: $0) == page }
    }

    public init() {}

    // MARK: Reading

    public init(reading data: Data?) { self.init(Self.raw(data)) }

    /// As an agent hands it over: a frame that design.json gives no width is as wide as its page says it is made for.
    public init(handedOver files: [String: Data]) { self.init(Self.raw(files[Self.file]), pages: files) }

    private static func raw(_ data: Data?) -> [String: JSON] {
        guard let data, data.count <= Most.bytes, case .object(let found)? = try? JSONDecoder().decode(JSON.self, from: data) else { return [:] }
        return found
    }

    /// The pages of `files`, as an agent hands them over, whose width neither design.json nor the page says: 1280 is Aere's.
    public static func widthless(_ files: [String: Data]) -> [String] {
        let frames = items(raw(files[file])["frames"], Most.frames)
        // (A page listed twice is one frame, the first.)
        let first = Dictionary(frames.compactMap { frame in frame["file"]?.text.map { ($0, frame) } }) { old, _ in old }
        let given = Set(first.filter { $0.value["width"]?.number != nil }.keys)
        var design = Self(handedOver: files)
        if files[file] == nil { design.add(pages: files) }
        return design.frames.map(\.file).filter { !given.contains($0) && files[$0].flatMap(width(of:)) == nil }
    }

    private static let knownTopKeys: Set<String> = ["slides", "pages", "frames", "notes", "lines", "dials"]
    private static let knownFrameKeys: Set<String> = ["id", "name", "file", "width", "height", "x", "y", "page", "covers"]
    private static let knownNoteKeys: Set<String> = ["id", "x", "y", "width", "height", "text"]
    private static let knownLineKeys: Set<String> = ["id", "points"]
    private static let knownDialKeys: Set<String> = ["id", "name", "kind", "value", "options", "min", "max", "step", "unit"]

    /// Unrecognized keys in `design.json` ignored while parsing (top-level, frame, note, line, or dial).
    /// Returned deduplicated and sorted so save-time diagnostics stay deterministic.
    public static func droppedKeys(in data: Data?) -> [String] {
        let root = raw(data)
        guard !root.isEmpty else { return [] }
        var dropped = Set<String>()
        for key in root.keys where !knownTopKeys.contains(key) { dropped.insert(key) }
        for item in items(root["frames"], Most.frames) {
            for key in item.keys where !knownFrameKeys.contains(key) { dropped.insert("frame.\(key)") }
        }
        for item in items(root["notes"], Most.notes) {
            for key in item.keys where !knownNoteKeys.contains(key) { dropped.insert("note.\(key)") }
        }
        for item in items(root["lines"], Most.lines) {
            for key in item.keys where !knownLineKeys.contains(key) { dropped.insert("line.\(key)") }
        }
        for item in items(root["dials"], Most.dials) {
            for key in item.keys where !knownDialKeys.contains(key) { dropped.insert("dial.\(key)") }
        }
        return dropped.sorted()
    }

    /// Groups of frames on the same page/canvas whose bounding boxes overlap (empty for slides).
    /// Frames without an explicit height use 800 as the fallback height for overlap checks.
    public func overlappingFrames() -> [FrameOverlap] {
        guard !isSlides, frames.count >= 2 else { return [] }
        let groups: [(page: String?, items: [Frame])] = if showsPageTabs {
            pages.map { tab in (tab, frames(on: tab).filter { !$0.awaitsPlace }) }
        } else {
            [(nil, frames.filter { !$0.awaitsPlace })]
        }
        func intersects(_ a: Frame, _ b: Frame) -> Bool {
            let ah = a.height ?? 800, bh = b.height ?? 800
            return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + ah && b.y < a.y + bh
        }
        var found: [FrameOverlap] = []
        for group in groups where group.items.count >= 2 {
            let items = group.items
            var visited = Array(repeating: false, count: items.count)
            for start in items.indices where !visited[start] {
                var stack = [start]
                var component: [Frame] = []
                visited[start] = true
                while let index = stack.popLast() {
                    let current = items[index]
                    component.append(current)
                    for other in items.indices where !visited[other] && intersects(current, items[other]) {
                        visited[other] = true
                        stack.append(other)
                    }
                }
                guard component.count >= 2 else { continue }
                let sortedFiles = component.map(\.file).sorted()
                let first = component[0]
                let sameOrigin = component.allSatisfy { $0.x == first.x && $0.y == first.y }
                found.append(FrameOverlap(page: group.page, files: sortedFiles, x: sameOrigin ? first.x : nil, y: sameOrigin ? first.y : nil))
            }
        }
        return found
    }

    private init(_ raw: [String: JSON], pages: [String: Data]? = nil) {
        var taken = Set<String>(), files = Set<String>()
        var right = 0.0
        isSlides = raw["slides"] == .bool(true)
        var parsedPages: [String] = []
        if case .array(let rawPages)? = raw["pages"] {
            for item in rawPages.prefix(Most.pages) {
                let name = Self.line(item, Most.name)
                if !name.isEmpty && !parsedPages.contains(name) { parsedPages.append(name) }
            }
        }
        for item in Self.items(raw["frames"], Most.frames) {
            guard let file = item["file"]?.text, Self.isFile(file), files.insert(file).inserted else { continue }
            let plain = Self.plainName(file)
            let id = Self.free(item["id"]?.text.flatMap { Self.isID($0) ? $0 : nil } ?? Self.id(from: plain), &taken)
            let given = Self.number(item["width"], 40, Most.side)
            let width = Self.whole(given ?? pages?[file].flatMap(Self.width(of:)) ?? 1_280)
            let awaitsWidth = given == nil && pages.map { $0[file] == nil } ?? false
            var height: Double?
            if let given = item["height"], given != .null { height = Self.whole(Self.number(given, 40, Most.side) ?? 800) }
            let x = Self.whole(Self.number(item["x"], -Most.place, Most.place) ?? right)
            let y = Self.whole(Self.number(item["y"], -Most.place, Most.place) ?? 0)
            right = max(right, x + width + Self.gap)
            let name = Self.line(item["name"], Most.name)
            let rawPage = Self.line(item["page"], Most.name)
            let framePage: String? = rawPage.isEmpty ? nil : rawPage
            if let framePage, !parsedPages.contains(framePage), parsedPages.count < Most.pages {
                parsedPages.append(framePage)
            }
            var frameCovers: [String] = []
            if case .array(let rawCovers)? = item["covers"] {
                for cover in rawCovers.prefix(Most.covers) {
                    let label = Self.line(cover, Most.name)
                    if !label.isEmpty && !frameCovers.contains(label) { frameCovers.append(label) }
                }
            }
            frames.append(Frame(id: id, name: name.isEmpty ? plain : name, file: file, width: width, x: x, y: y, height: height, page: framePage,
                                covers: frameCovers.isEmpty ? nil : frameCovers, awaitsWidth: awaitsWidth,
                                awaitsPlace: Self.number(item["x"], -Most.place, Most.place) == nil && frames.contains { $0.awaitsWidth }))
        }
        if !isSlides {
            self.pages = parsedPages
            if parsedPages.count >= 2, let fallback = parsedPages.first {
                for index in frames.indices {
                    if let assigned = frames[index].page, parsedPages.contains(assigned) { continue }
                    frames[index].page = fallback
                }
            }
        }
        if isSlides {
            for index in frames.indices { frames[index].covers = nil }
            lineUp()
        }
        for item in isSlides ? [] : Self.items(raw["notes"], Most.notes) {
            func at(_ key: String) -> Double { Self.whole(Self.number(item[key], -Most.place, Most.place) ?? 0) }
            notes.append(Note(id: Self.free(item["id"]?.text.flatMap { Self.isID($0) ? $0 : nil } ?? "note", &taken), x: at("x"), y: at("y"),
                              width: Self.whole(Self.number(item["width"], 80, 2_000) ?? 240), height: Self.whole(Self.number(item["height"], 60, 2_000) ?? 180),
                              text: Self.cut(item["text"]?.text ?? "", Most.words)))
        }
        for item in isSlides ? [] : Self.items(raw["lines"], Most.lines) {
            guard case .array(let given)? = item["points"] else { continue }
            let points = given.prefix(Most.points).compactMap(\.number)
            guard points.count == min(given.count, Most.points), points.count >= 4, points.count % 2 == 0,
                  points.allSatisfy({ abs($0) <= Most.place }) else { continue }
            lines.append(Line(id: Self.free(item["id"]?.text.flatMap { Self.isID($0) ? $0 : nil } ?? "line", &taken), points: points))
        }
        var names = Set<String>()
        for item in Self.items(raw["dials"], Most.dials) {
            guard let id = item["id"]?.text, Self.isID(id), !names.contains(id), let kind = Self.dial(item) else { continue }
            names.insert(id)
            let name = Self.line(item["name"], Most.name)
            dials.append(Dial(id: id, name: name.isEmpty ? id : name, kind: kind))
        }
    }

    /// Slides stand in their order.
    private mutating func lineUp() {
        for k in frames.indices {
            (frames[k].width, frames[k].height) = (Self.slide.width, Self.slide.height)
            (frames[k].x, frames[k].y) = (Double(k) * (Self.slide.width + Self.gap), 0)
        }
    }

    private static func dial(_ item: [String: JSON]) -> Dial.Kind? {
        var options: [String] = []
        if case .array(let given)? = item["options"] { options = Array(given.compactMap(\.text).prefix(Most.options)) }
        switch item["kind"]?.text {
        case "color":
            options = options.filter(isColour)
            guard let value = item["value"]?.text.flatMap({ isColour($0) ? $0 : nil }) ?? options.first else { return nil }
            return .color(value, options: options)
        case "range":
            let low = number(item["min"], -10_000, 10_000) ?? 0, high = number(item["max"], -10_000, 10_000) ?? 100
            guard high > low else { return nil }
            let unit = item["unit"]?.text ?? ""
            let isUnit = unit == "%" || (unit.utf8.count <= 4 && unit.utf8.allSatisfy(isLetter))
            return .range(number(item["value"], low, high) ?? low, min: low, max: high, step: min(high - low, max(0.001, item["step"]?.number ?? 1)),
                          unit: isUnit ? unit : "")
        case "switch":
            return .toggle(item["value"] != .bool(false))
        case "choice":
            options = options.map { line(.string($0), 40) }.filter { option in
                !option.isEmpty && option.unicodeScalars.allSatisfy { isWordCharacter($0) || " ._-".unicodeScalars.contains($0) }
            }
            guard options.count >= 2 else { return nil }
            let value = item["value"]?.text ?? ""
            return .choice(options.contains(value) ? value : options[0], options: options)
        default:
            return nil
        }
    }

    // MARK: Writing

    /// As the canvas writes it: one thing to a line.
    public var data: Data { Data(text.utf8) }

    var text: String {
        func part(_ name: String, _ items: [Fields]) -> String {
            items.isEmpty ? "  \"\(name)\": []" : "  \"\(name)\": [\n" + items.map { "    " + JSON.written($0) }.joined(separator: ",\n") + "\n  ]"
        }
        let parts = fields
        let pagesLine = pages.isEmpty ? [] : ["  \"pages\": \(JSON.array(pages.map(JSON.string)).written)"]
        let written = (isSlides ? ["  \"slides\": true"] : []) + pagesLine + parts.filter { $0.name == "frames" || !$0.items.isEmpty }.map { part($0.name, $0.items) }
        return "{\n" + written.joined(separator: ",\n") + "\n}\n"
    }

    fileprivate typealias Fields = [(key: String, value: JSON)]

    private var fields: [(name: String, items: [Fields])] {
        let frameItems: [Fields] = frames.map { frame in
            var item: Fields = [("id", .string(frame.id)), ("name", .string(frame.name)), ("file", .string(frame.file))]
            guard !isSlides else { return item }
            if !frame.awaitsWidth { item.append(("width", .number(frame.width))) }
            if !frame.awaitsPlace { item.append(("x", .number(frame.x))) }
            item.append(("y", .number(frame.y)))
            if let height = frame.height { item.append(("height", .number(height))) }
            if let page = frame.page { item.append(("page", .string(page))) }
            if let covers = frame.covers, !covers.isEmpty {
                item.append(("covers", .array(covers.map(JSON.string))))
            }
            return item
        }
        return [("frames", frameItems),
        ("notes", notes.map { note in
            [("id", .string(note.id)), ("x", .number(note.x)), ("y", .number(note.y)), ("width", .number(note.width)), ("height", .number(note.height)),
             ("text", .string(note.text))]
        }),
        ("lines", lines.map { [("id", .string($0.id)), ("points", .array($0.points.map(JSON.number)))] }),
        ("dials", dials.map { dial in
            let start: Fields = [("id", .string(dial.id)), ("name", .string(dial.name))]
            switch dial.kind {
            case .color(let value, let options):
                return start + [("kind", .string("color")), ("options", .array(options.map(JSON.string))), ("value", .string(value))]
            case .range(let value, let low, let high, let step, let unit):
                return start + [("kind", .string("range")), ("min", .number(low)), ("max", .number(high)), ("step", .number(step)), ("unit", .string(unit)),
                                ("value", .number(value))]
            case .toggle(let isOn): return start + [("kind", .string("switch")), ("value", .bool(isOn))]
            case .choice(let value, let options):
                return start + [("kind", .string("choice")), ("options", .array(options.map(JSON.string))), ("value", .string(value))]
            }
        })]
    }

    // MARK: Changing

    /// The files of a design made of one page.
    public static func files(page: Data, isSlides: Bool = false) -> [String: Data] {
        var design = Self()
        design.isSlides = isSlides
        let name = isSlides ? "slide-1.html" : "page.html"
        design.add(name, width: width(of: page) ?? 1_280)
        return [name: page, file: design.data]
    }

    /// Synthesizes a `design.json` for a legacy `page` artifact that has HTML files but no `design.json` yet,
    /// placing `entry` as the first frame named "Page" so it opens seamlessly on the unified pan/zoom canvas.
    public static func files(forPage files: [String: Data], entry: String = "index.html") -> [String: Data] {
        guard files[file] == nil else { return files }
        var out = files
        var design = Self()
        if let page = out[entry] {
            design.add(entry, name: "Page", width: width(of: page) ?? 1_280)
            let rest = out.filter { $0.key != entry && isFile($0.key) }
            if !rest.isEmpty { design.add(pages: rest) }
        } else {
            design.add(pages: out.filter { isFile($0.key) })
        }
        if !design.frames.isEmpty { out[file] = design.data }
        return out
    }

    /// A frame for `file`, to the right of the others. False: it has one, there is no room, or it isn't a page.
    @discardableResult
    public mutating func add(_ file: String, name: String? = nil, width: Double = 1_280, height: Double? = nil) -> Bool {
        guard Self.isFile(file), !frames.contains(where: { $0.file == file }), frames.count < Most.frames else { return false }
        var taken = Set(ids)
        let plain = Self.plainName(file)
        let given = Self.line(.string(name ?? ""), Most.name)
        frames.append(Frame(id: Self.free(Self.id(from: plain), &taken), name: given.isEmpty ? plain.prefix(1).uppercased() + plain.dropFirst() : given, file: file,
                            width: width, x: frames.map { $0.x + $0.width + Self.gap }.max() ?? 0, y: frames.map(\.y).min() ?? 0, height: height, awaitsPlace: frames.contains { $0.awaitsWidth }))
        if isSlides {
            for index in frames.indices { frames[index].covers = nil }
            lineUp()
        }
        return true
    }

    /// Pages that came without a design.json: side by side, the one people begin with first (slide 2 before slide 10), each as wide as it says it is made for.
    public mutating func add(pages: [String: Data]) {
        let starts = ["index", "home", "start", "main", "welcome"]
        let rank = { (file: String) in starts.firstIndex(of: String(file.prefix { $0 != "." }).lowercased()) ?? starts.count }
        for file in pages.keys.filter({ !$0.contains("/") }).sorted(by: { rank($0) == rank($1) ? $0.compare($1, options: .numeric) == .orderedAscending : rank($0) < rank($1) }) { add(file, width: pages[file].flatMap(Self.width) ?? 1_280) }
    }

    /// The width in a page's `<meta name="viewport" content="width=390">`. Nil: none, or the screen's own.
    public static func width(of page: Data) -> Double? {
        let head = String(decoding: page.prefix(8_192), as: UTF8.self)
        guard let tag = head.range(of: #"<meta\s[^>]*viewport[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
              let said = head[tag].range(of: #"(?<![\w-])width\s*=\s*[0-9]{2,5}"#, options: [.regularExpression, .caseInsensitive]),
              let width = Double(head[said].drop { !$0.isNumber }), (200...4_000).contains(width) else { return nil }
        return width
    }

    /// What the person changed on the canvas: the whole design.json, and the files that changed (nil: gone).
    public struct Change: Equatable, Sendable {
        public var design: Data
        public var files: [String: Data?]
        public init(design: Data, files: [String: Data?] = [:]) {
            self.design = design
            self.files = files
        }
    }

    /// `files` (the newest version's) with the person's change in them. `base` is the design.json the canvas was showing: where another one was
    /// saved since, both stay, thing by thing, and where both changed the same the person's counts.
    public static func applying(_ change: Change, base: Data?, to files: [String: Data]) -> [String: Data] {
        var files = files
        for (name, data) in change.files where isFile(name) { files[name] = data }
        var design = Self(reading: change.design)
        if let base, let theirs = files[file], theirs != base {
            let (old, new) = (Self(reading: base), Self(reading: theirs))
            let written = Set(change.files.compactMap { $0.value == nil ? nil : $0.key })
            design = merged(base: old, mine: design, theirs: new, written: written)
            // (Somebody else took its page away: a frame that was only moved here goes too.)
            design.frames.removeAll { frame in
                files[frame.file] == nil && old.frames.contains { $0.file == frame.file } && !new.frames.contains { $0.file == frame.file }
            }
        }
        // (One that has no page yet stays: its agent is still drawing it.)
        design.frames.removeAll { frame in files[frame.file] == nil && change.files.contains { $0.key == frame.file && $0.value == nil } }
        design.wait(as: Self(handedOver: files))
        files[file] = design.data
        return files
    }

    /// The canvas writes a width and a place for every frame. Those that nobody gave, as in `stored`, still wait for their page; a height says that the person chose a size, and a pen's line was drawn where the frames stand.
    private mutating func wait(as stored: Self) {
        let given = self
        for (k, frame) in frames.enumerated() {
            guard let was = stored.frames.first(where: { $0.file == frame.file }) else { continue }
            frames[k].awaitsWidth = was.awaitsWidth && was.width == frame.width && was.height == frame.height
            frames[k].awaitsPlace = was.awaitsPlace && was.x == frame.x && lines.isEmpty
        }
        // (One it stands beside was moved: it stays where the person sees it.)
        if Self(reading: data).frames.map(\.x) != given.frames.map(\.x) { for k in frames.indices { frames[k].awaitsPlace = false } }
    }

    /// `written`: the pages the person changed. A frame somebody else took away meanwhile stays with such a page.
    static func merged(base: Self, mine: Self, theirs: Self, written: Set<String> = []) -> Self {
        let theirs = theirs.apart(from: mine, since: base)
        var raw: [String: JSON] = [:]
        for ((old, own), new) in zip(zip(base.fields, mine.fields), theirs.fields) {
            func byID(_ items: [Fields]) -> [String: [String: JSON]] {
                Dictionary(items.map { ($0[0].value.text ?? "", Dictionary($0.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })) }, uniquingKeysWith: { first, _ in first })
            }
            let before = byID(old.items), ours = byID(own.items), after = byID(new.items)
            func both(_ id: String) -> [String: JSON]? {
                guard let mine = ours[id] else { return before[id] == nil ? after[id] : nil }  // (gone: the person deleted it)
                guard var result = after[id] else {
                    // The agent deleted it, and the person didn't touch it.
                    return mine != before[id] || mine["file"]?.text.map(written.contains) == true ? mine : nil
                }
                for key in Set(mine.keys).union(before[id]?.keys ?? [:].keys) where mine[key] != before[id]?[key] { result[key] = mine[key] }
                return result
            }
            let ids = new.items.compactMap { $0[0].value.text }
            raw[new.name] = .array((ids + own.items.compactMap { $0[0].value.text }.filter { after[$0] == nil }).compactMap(both).map(JSON.object))
        }
        // (Which of the two they are doesn't change: Aere writes that by the artifact's kind.)
        raw["slides"] = .bool(mine.isSlides)
        var keptPages: [String] = []
        for name in theirs.pages + mine.pages where !keptPages.contains(name) && keptPages.count < Most.pages {
            keptPages.append(name)
        }
        if !keptPages.isEmpty { raw["pages"] = .array(keptPages.map(JSON.string)) }
        var result = Self(raw)
        if mine.isSlides { result.sort(base: base, mine: mine, theirs: theirs) }
        return result
    }

    /// Slides in the person's order if they moved any, else in the other's. One that only the other has comes after the slide it stood after.
    private mutating func sort(base: Self, mine: Self, theirs: Self) {
        let (old, own, new) = (base.frames.map(\.id), mine.frames.map(\.id), theirs.frames.map(\.id))
        let isMoved = own.filter(old.contains) != old.filter(own.contains)
        var order = isMoved ? own : new
        let other = isMoved ? new : own
        for (k, id) in other.enumerated() where !order.contains(id) {
            order.insert(id, at: other[..<k].last.flatMap(order.firstIndex).map { $0 + 1 } ?? 0)
        }
        frames.sort { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
        lineUp()
    }

    /// Both added something since `base` and called it the same ("note"): these are two things, and this one's gets another id.
    private func apart(from mine: Self, since base: Self) -> Self {
        var own = self
        let known = Set(base.ids)
        var taken = Set(base.ids + mine.ids + ids)
        for (k, frame) in own.frames.enumerated() where !known.contains(frame.id) && mine.frames.contains(where: { $0.id == frame.id && $0.file != frame.file }) {
            own.frames[k].id = Self.free(frame.id, &taken)
        }
        for (k, note) in own.notes.enumerated() where !known.contains(note.id) && mine.notes.contains(where: { $0.id == note.id && ($0.x, $0.y) != (note.x, note.y) }) {
            own.notes[k].id = Self.free(note.id, &taken)
        }
        for (k, line) in own.lines.enumerated() where !known.contains(line.id) && mine.lines.contains(where: { $0.id == line.id && $0.points != line.points }) {
            own.lines[k].id = Self.free(line.id, &taken)
        }
        return own
    }

    private var ids: [String] { frames.map(\.id) + notes.map(\.id) + lines.map(\.id) }

    // MARK: Dials on a page

    /// What the dials do to a page: custom properties (`var(--round)`), and for switches and choices an attribute on <html>
    /// (`html[data-card="off"]`). Three times `:root`, so that a page's own defaults don't win.
    public var dialled: (css: String, attributes: [String: String]) {
        var styles: [String] = [], attributes: [String: String] = [:]
        for dial in dials {
            switch dial.kind {
            case .color(let value, _): styles.append("--\(dial.id):\(value)")
            case .range(let value, _, _, _, let unit): styles.append("--\(dial.id):\(JSON.text(value))\(unit)")
            case .toggle(let isOn): attributes["data-\(dial.id.lowercased())"] = isOn ? "on" : "off"
            case .choice(let value, _): attributes["data-\(dial.id.lowercased())"] = value
            }
        }
        return (styles.isEmpty ? "" : ":root:root:root{\(styles.joined(separator: ";"))}", attributes)
    }

    /// The same as HTML that goes before a page's own (after its doctype). An <html> tag that comes later only adds the attributes that aren't
    /// there yet, so these count. "" without dials.
    public var dialledHTML: String {
        let (css, attributes) = dialled
        let words = attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\($0.value)\"" }.joined()  // (letters, digits, space, "._-")
        return (words.isEmpty ? "" : "<html\(words)>") + (css.isEmpty ? "" : "<style data-aere-own>\(css)</style>")
    }

    // MARK: What may be in it

    /// A page of the design's own: "page.html", "screens/pay.html".
    public static func isFile(_ name: String) -> Bool {
        let low = name.lowercased()
        guard name.utf16.count <= 200, low.hasSuffix(".html") || low.hasSuffix(".htm"),
              !name.unicodeScalars.contains(where: { "\\:?#%".unicodeScalars.contains($0) || isUnseen($0) }) else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    /// A colour as CSS writes it, and nothing more: it is put into a page's style.
    static func isColour(_ value: String) -> Bool {
        guard value.utf16.count <= 60 else { return false }
        let low = value.lowercased().utf8
        guard value.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        if low.first == UInt8(ascii: "#") {
            return [4, 5, 7, 9].contains(low.count) && low.dropFirst().allSatisfy { isDigit($0) || (0x61...0x66).contains($0) }
        }
        if let open = low.firstIndex(of: UInt8(ascii: "(")) {
            let inside = low[low.index(after: open)...]
            return ["rgb", "rgba", "hsl", "hsla", "oklch", "oklab", "lab", "lch"].contains(String(low[..<open]) ?? "") && inside.last == UInt8(ascii: ")")
                && inside.dropLast().allSatisfy { isDigit($0) || isLetter($0) || ".,%/ +-".utf8.contains($0) }
        }
        return (3...24).contains(low.count) && low.allSatisfy(isLetter)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) || (0x41...0x5A).contains(byte) }

    static func isID(_ value: String) -> Bool {
        (1...40).contains(value.utf8.count) && value.utf8.first.map(isLetter) == true && value.utf8.allSatisfy { isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "-") }
    }

    private static func isUnseen(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .format].contains(scalar.properties.generalCategory)
    }

    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    private static func plainName(_ file: String) -> String {
        let last = file.split(separator: "/").last.map(String.init) ?? file
        return last.lastIndex(of: ".").map { String(last[..<$0]) } ?? last
    }

    private static func id(from plain: String) -> String {
        var id = ""
        for byte in plain.lowercased().unicodeScalars {
            if byte.isASCII, isLetter(UInt8(byte.value)) || isDigit(UInt8(byte.value)) { id.unicodeScalars.append(byte) } else if !id.hasSuffix("-") { id += "-" }
        }
        id = String(id.drop { !$0.isLetter })
        while id.hasSuffix("-") { id.removeLast() }
        id = String(id.prefix(30))
        return id.isEmpty ? "frame" : id
    }

    private static func free(_ wanted: String, _ taken: inout Set<String>) -> String {
        var id = wanted, count = 2
        while taken.contains(id) {
            id = "\(wanted)-\(count)"
            count += 1
        }
        taken.insert(id)
        return id
    }

    private static func items(_ value: JSON?, _ limit: Int) -> [[String: JSON]] {
        guard case .array(let list)? = value else { return [] }
        return Array(list.lazy.compactMap { if case .object(let item) = $0 { item } else { nil } }.prefix(limit))
    }

    private static func number(_ value: JSON?, _ low: Double, _ high: Double) -> Double? {
        value?.number.map { min(high, max(low, $0)) }
    }

    /// As JavaScript rounds.
    private static func whole(_ value: Double) -> Double { (value + 0.5).rounded(.down) }

    /// On one line, without what doesn't show.
    private static func line(_ value: JSON?, _ limit: Int) -> String {
        var kept = String.UnicodeScalarView()
        var wasUnseen = false
        for scalar in (value?.text ?? "").unicodeScalars {
            let isGone = isUnseen(scalar) || [.lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
            if !isGone { kept.append(scalar) } else if !wasUnseen { kept.append(" ") }
            wasUnseen = isGone
        }
        return cut(String(kept).trimmingCharacters(in: .whitespacesAndNewlines), limit)
    }

    /// At most `limit` of JavaScript's characters.
    private static func cut(_ text: String, _ limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var kept = String.UnicodeScalarView(), count = 0
        for scalar in text.unicodeScalars {
            count += scalar.value > 0xFFFF ? 2 : 1
            guard count <= limit else { break }
            kept.append(scalar)
        }
        return String(kept)
    }
}

/// Any JSON.
nonisolated private enum JSON: Equatable, Sendable, Decodable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(from decoder: any Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode([JSON].self) { self = .array(value) }
        else { self = .object(try box.decode([String: JSON].self)) }
    }

    var text: String? { if case .string(let value) = self { value } else { nil } }
    var number: Double? { if case .number(let value) = self, value.isFinite { value } else { nil } }

    /// Without a point where there is nothing after it.
    static func text(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : "\(value)"
    }

    static func written(_ fields: [(key: String, value: JSON)]) -> String {
        "{" + fields.map { "\"\($0.key)\":\($0.value.written)" }.joined(separator: ",") + "}"
    }

    fileprivate var written: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let value): return Self.text(value)
        case .string(let value):
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        case .array(let list): return "[" + list.map(\.written).joined(separator: ",") + "]"
        case .object(let fields): return Self.written(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        }
    }
}
