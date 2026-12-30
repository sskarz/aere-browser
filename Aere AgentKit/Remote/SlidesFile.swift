//
//  SlidesFile.swift
//  AereAgentKit
//
//  Slides as a PowerPoint file (.pptx), written by Aere itself: for each slide a picture of all that isn't words as its background, and the
//  words on it as text that can be changed. A .pptx is a ZIP of XML files (ECMA-376); this writes the few that have to be there.
//

import Foundation

nonisolated public enum SlidesFile {
    /// Words on a slide, where and how they stand. All measures are the page's own pixels.
    public struct Words: Codable, Equatable, Sendable {
        public struct Run: Codable, Equatable, Sendable {
            /// "\n": the line ends here.
            public var text: String
            /// As CSS says it: "\"Bricolage Grotesque\", sans-serif".
            public var font: String
            public var size: Double
            public var isBold: Bool
            public var isItalic: Bool
            public var isUnderlined: Bool
            /// Red, green, blue (0…255) and how solid (0…1).
            public var colour: [Double]
            public var spacing: Double

            public init(text: String, font: String = "", size: Double = 16, isBold: Bool = false, isItalic: Bool = false, isUnderlined: Bool = false,
                        colour: [Double] = [0, 0, 0, 1], spacing: Double = 0) {
                (self.text, self.font, self.size, self.isBold, self.isItalic) = (text, font, size, isBold, isItalic)
                (self.isUnderlined, self.colour, self.spacing) = (isUnderlined, colour, spacing)
            }
        }
        public var x: Double, y: Double, width: Double, height: Double
        /// "left", "center", "right" or "justify".
        public var align: String
        public var lineHeight: Double
        /// All on one line: it stays there with another font, too.
        public var isLine: Bool
        public var runs: [Run]

        public init(x: Double, y: Double, width: Double, height: Double, align: String = "left", lineHeight: Double, isLine: Bool, runs: [Run]) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
            (self.align, self.lineHeight, self.isLine, self.runs) = (align, lineHeight, isLine, runs)
        }
    }

    public struct Slide: Sendable {
        public var name: String
        /// All of it but its words, as a PNG.
        public var picture: Data
        public var words: [Words]

        public init(name: String, picture: Data, words: [Words]) { (self.name, self.picture, self.words) = (name, picture, words) }
    }

    // MARK: The file

    public static func powerPoint(_ slides: [Slide], title: String, made: Date = Date()) -> Data {
        let numbers = Array(slides.indices.map { $0 + 1 })
        var zip = Zip(date: made)
        func add(_ name: String, _ body: String) { zip.add(name, Data((#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n" + body).utf8)) }
        func relations(_ list: [(id: String, type: String, target: String)]) -> String {
            #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
                + list.map { #"<Relationship Id="\#($0.id)" Type="\#($0.type.hasPrefix("http") ? $0.type : office + "/" + $0.type)" Target="\#($0.target)"/>"# }.joined() + "</Relationships>"
        }
        let part = "application/vnd.openxmlformats-officedocument.presentationml."
        var kinds: [(String, String)] = [("ppt/presentation.xml", part + "presentation.main+xml"), ("ppt/slideMasters/slideMaster1.xml", part + "slideMaster+xml")]
        kinds.append(("ppt/slideLayouts/slideLayout1.xml", part + "slideLayout+xml"))
        kinds.append(("ppt/theme/theme1.xml", "application/vnd.openxmlformats-officedocument.theme+xml"))
        kinds.append(("docProps/core.xml", "application/vnd.openxmlformats-package.core-properties+xml"))
        kinds.append(("docProps/app.xml", "application/vnd.openxmlformats-officedocument.extended-properties+xml"))
        for number in numbers { kinds.append(("ppt/slides/slide\(number).xml", part + "slide+xml")) }
        let start = #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>"#
        add("[Content_Types].xml", start + kinds.map { #"<Override PartName="/\#($0.0)" ContentType="\#($0.1)"/>"# }.joined() + "</Types>")
        add("_rels/.rels", relations([("rId1", "officeDocument", "ppt/presentation.xml"),
                                      ("rId2", "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties", "docProps/core.xml"),
                                      ("rId3", "extended-properties", "docProps/app.xml")]))
        let day = made.formatted(.iso8601)
        add("docProps/core.xml", #"<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\#(escape(title))</dc:title><dcterms:created xsi:type="dcterms:W3CDTF">\#(day)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\#(day)</dcterms:modified></cp:coreProperties>"#)
        add("docProps/app.xml", #"<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>Aere</Application><Slides>\#(slides.count)</Slides></Properties>"#)

        let wide = emu(ArtifactDesign.slide.width), tall = emu(ArtifactDesign.slide.height)
        add("ppt/presentation.xml", #"<p:presentation \#(spaces) saveSubsetFonts="1"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>"#
            + (slides.isEmpty ? "" : "<p:sldIdLst>" + numbers.map { #"<p:sldId id="\#(255 + $0)" r:id="rId\#($0 + 2)"/>"# }.joined() + "</p:sldIdLst>")
            + #"<p:sldSz cx="\#(wide)" cy="\#(tall)"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>"#)
        add("ppt/_rels/presentation.xml.rels", relations([("rId1", "slideMaster", "slideMasters/slideMaster1.xml"), ("rId2", "theme", "theme/theme1.xml")]
            + numbers.map { ("rId\($0 + 2)", "slide", "slides/slide\($0).xml") }))
        add("ppt/theme/theme1.xml", theme)
        add("ppt/slideMasters/slideMaster1.xml", #"<p:sldMaster \#(spaces)><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree>\#(group)</p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>"#)
        add("ppt/slideMasters/_rels/slideMaster1.xml.rels", relations([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "theme", "../theme/theme1.xml")]))
        add("ppt/slideLayouts/slideLayout1.xml", #"<p:sldLayout \#(spaces) type="blank" preserve="1"><p:cSld name="Blank"><p:spTree>\#(group)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"#)
        add("ppt/slideLayouts/_rels/slideLayout1.xml.rels", relations([("rId1", "slideMaster", "../slideMasters/slideMaster1.xml")]))
        for (k, slide) in slides.enumerated() {
            let number = k + 1
            zip.add("ppt/media/image\(number).png", slide.picture)
            add("ppt/slides/_rels/slide\(number).xml.rels", relations([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "image", "../media/image\(number).png")]))
            add("ppt/slides/slide\(number).xml", #"<p:sld \#(spaces)><p:cSld name="\#(escape(slide.name))"><p:bg><p:bgPr><a:blipFill dpi="0" rotWithShape="1"><a:blip r:embed="rId2"/><a:srcRect/><a:stretch><a:fillRect/></a:stretch></a:blipFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\#(group)"#
                + slide.words.enumerated().map { box($0.element, id: $0.offset + 2) }.joined() + "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>")
        }
        return zip.end()
    }

    // MARK: Words

    static func box(_ words: Words, id: Int) -> String {
        let side = ["center": "ctr", "right": "r", "justify": "just"][words.align] ?? "l"
        // (Another font may be wider: a little room, on the sides where it doesn't show.)
        let room = words.isLine ? 0 : words.width * 0.015
        let x = words.x - (side == "ctr" ? room / 2 : side == "r" ? room : 0)
        let paragraph = #"<a:pPr marL="0" indent="0" algn="\#(side)"><a:lnSpc><a:spcPts val="\#(hundredths(words.lineHeight, 100, 158_400))"/></a:lnSpc><a:spcBef><a:spcPts val="0"/></a:spcBef><a:spcAft><a:spcPts val="0"/></a:spcAft><a:buNone/></a:pPr>"#
        let runs = words.runs.map { run in
            let look = look(run)
            return run.text == "\n" ? #"<a:br><a:rPr \#(look.attributes)>\#(look.inside)</a:rPr></a:br>"#
                : #"<a:r><a:rPr \#(look.attributes)>\#(look.inside)</a:rPr><a:t>\#(escape(run.text))</a:t></a:r>"#
        }.joined()
        let name = escape(String(words.runs.map(\.text).joined().prefix(40)))
        return #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="\#(name)"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="\#(emu(x))" y="\#(emu(words.y))"/><a:ext cx="\#(max(1, emu(words.width + room)))" cy="\#(max(1, emu(words.height)))"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>"#
            + #"<p:txBody><a:bodyPr wrap="\#(words.isLine ? "none" : "square")" lIns="0" tIns="0" rIns="0" bIns="0" rtlCol="0" anchor="t"><a:noAutofit/></a:bodyPr><a:lstStyle/><a:p>\#(paragraph)\#(runs)</a:p></p:txBody></p:sp>"#
    }

    private static func look(_ run: Words.Run) -> (attributes: String, inside: String) {
        let colour = run.colour + Array(repeating: 1, count: max(0, 4 - run.colour.count))
        let hex = colour.prefix(3).map { part in
            let text = String(Int(clamped(part, 0, 255).rounded()), radix: 16, uppercase: true)
            return text.count < 2 ? "0" + text : text
        }.joined()
        let alpha = colour[3] < 0.995 ? #"<a:alpha val="\#(Int(clamped(colour[3], 0, 1) * 100_000))"/>"# : ""
        let font = escape(typeface(run.font))
        var attributes = #"lang="en-US" sz="\#(hundredths(run.size, 100, 400_000))" b="\#(run.isBold ? 1 : 0)" i="\#(run.isItalic ? 1 : 0)""#
        if run.isUnderlined { attributes += #" u="sng""# }
        if abs(run.spacing) > 0.01 { attributes += #" spc="\#(hundredths(run.spacing, -40_000, 40_000))""# }
        return (attributes + #" dirty="0""#, #"<a:solidFill><a:srgbClr val="\#(hex)">\#(alpha)</a:srgbClr></a:solidFill><a:latin typeface="\#(font)"/><a:ea typeface="\#(font)"/><a:cs typeface="\#(font)"/>"#)
    }

    /// The first font a page asks for. The system's own have no name anywhere else: one that every computer has stands in.
    static func typeface(_ font: String) -> String {
        let first = font.split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
        switch first.lowercased() {
        case "", "system-ui", "-apple-system", "blinkmacsystemfont", "sans-serif", "ui-sans-serif", "ui-rounded", ".applesystemuifont": return "Arial"
        case "serif", "ui-serif": return "Georgia"
        case "monospace", "ui-monospace": return "Courier New"
        default: return String(first.prefix(60))
        }
    }

    private static func clamped(_ value: Double, _ low: Double, _ high: Double) -> Double { value.isFinite ? min(high, max(low, value)) : low }
    /// A pixel is 9,525 of PowerPoint's units, and 0.75 points.
    private static func emu(_ value: Double) -> Int { Int((clamped(value, -100_000, 100_000) * 9_525).rounded()) }
    private static func hundredths(_ value: Double, _ low: Double, _ high: Double) -> Int { Int(clamped(value * 75, low, high).rounded()) }

    /// (What XML can't hold is left out.)
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out += " "
            default: if scalar.value >= 0x20, scalar.value != 0xFFFE, scalar.value != 0xFFFF { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    // MARK: What every file needs

    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let spaces = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
    private static let group = #"<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>"#

    private static let theme: String = {
        let colours = [("dk1", "161512"), ("lt1", "FFFFFF"), ("dk2", "6B675D"), ("lt2", "F5F4EF"), ("accent1", "C8281E"), ("accent2", "2B5FC1"), ("accent3", "12443F"),
                       ("accent4", "F2B632"), ("accent5", "8E5BB5"), ("accent6", "6B675D"), ("hlink", "2B5FC1"), ("folHlink", "8E5BB5")]
        let fill = #"<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>"#
        let font = #"<a:latin typeface="Arial"/><a:ea typeface=""/><a:cs typeface=""/>"#
        let three = fill + fill + fill
        var parts = [#"<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Aere"><a:themeElements><a:clrScheme name="Aere">"#]
        for (name, colour) in colours { parts.append(#"<a:\#(name)><a:srgbClr val="\#(colour)"/></a:\#(name)>"#) }
        parts.append(#"</a:clrScheme><a:fontScheme name="Aere"><a:majorFont>\#(font)</a:majorFont><a:minorFont>\#(font)</a:minorFont></a:fontScheme>"#)
        parts.append(#"<a:fmtScheme name="Aere"><a:fillStyleLst>\#(three)</a:fillStyleLst><a:lnStyleLst>"#)
        for width in [6_350, 12_700, 19_050] { parts.append(#"<a:ln w="\#(width)">\#(fill)</a:ln>"#) }
        parts.append("</a:lnStyleLst><a:effectStyleLst>")
        for _ in 0..<3 { parts.append("<a:effectStyle><a:effectLst/></a:effectStyle>") }
        parts.append("</a:effectStyleLst><a:bgFillStyleLst>\(three)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>")
        return parts.joined()
    }()
}

/// A ZIP. Its XML is pressed together: where it isn't, Quick Look gives every slide the first one's picture. (Its pictures are already.)
nonisolated struct Zip {
    private var data = Data(), list = Data(), count = 0
    private let time: UInt16, day: UInt16

    init(date: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let at = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func part(_ value: Int?) -> UInt16 { UInt16(clamping: value ?? 0) }
        let clock: UInt16 = part(at.hour) << 11 + part(at.minute) << 5
        time = clock + part(at.second) / 2
        let year: UInt16 = min(127, part((at.year ?? 1980) - 1980)), months: UInt16 = part(at.month) << 5
        day = year << 9 + months + part(at.day)
    }

    mutating func add(_ name: String, _ body: Data) {
        let start = UInt32(data.count), bytes = Data(name.utf8), pressed = name.hasSuffix(".png") ? nil : Self.pressed(body), stored = pressed ?? body
        var facts = Data()
        // (0x0800: names are UTF-8.)
        for value in [20, 0x0800, pressed == nil ? 0 : 8, time, day] as [UInt16] { facts.put(value) }
        for value in [Self.sum(body), UInt32(stored.count), UInt32(body.count)] { facts.put(value) }
        facts.put(UInt16(bytes.count))
        facts.put(0 as UInt16)
        data.put(0x0403_4B50 as UInt32)
        data += facts + bytes + stored
        list.put(0x0201_4B50 as UInt32)
        list.put(20 as UInt16)
        list += facts
        for value in [0, 0, 0] as [UInt16] { list.put(value) }
        list.put(0 as UInt32)
        list.put(start)
        list += bytes
        count += 1
    }

    /// As a ZIP presses it ("deflate"), where this computer can and it gets smaller.
    private static func pressed(_ body: Data) -> Data? {
        #if canImport(Darwin)
        guard let small = try? (body as NSData).compressed(using: .zlib) as Data, small.count < body.count else { return nil }
        return small
        #else
        return nil
        #endif
    }

    func end() -> Data {
        var all = data + list
        all.put(0x0605_4B50 as UInt32)
        for value in [0, 0, UInt16(count), UInt16(count)] { all.put(value) }
        all.put(UInt32(list.count))
        all.put(UInt32(data.count))
        all.put(0 as UInt16)
        return all
    }

    private static let table: [UInt32] = (0..<256).map { start in
        var sum = UInt32(start)
        for _ in 0..<8 { sum = sum & 1 == 1 ? 0xEDB8_8320 ^ (sum >> 1) : sum >> 1 }
        return sum
    }

    /// CRC-32.
    static func sum(_ data: Data) -> UInt32 {
        let table: [UInt32] = table
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> UInt32 in
            var sum: UInt32 = .max
            for byte: UInt8 in bytes {
                let place: UInt32 = (sum ^ UInt32(byte)) & 0xFF
                sum = table[Int(place)] ^ (sum >> 8)
            }
            return ~sum
        }
    }
}

nonisolated private extension Data {
    mutating func put(_ value: UInt16) { append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)]) }
    mutating func put(_ value: UInt32) { for shift in [0, 8, 16, 24] as [UInt32] { append(UInt8(value >> shift & 0xFF)) } }
}
