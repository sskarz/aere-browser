//
//  DemoScreen.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) The screen of the Mac that isn't there (`PhoneDemo`): a desk with two windows and a pointer that wanders,
//  drawn here and sent as a real Mac sends its own. Once the phone may use it, the pointer goes where it is told and the note takes what is
//  written. Everything between it and the page is the real thing.
//

import AereAgentKit
import AerePhoneKit
import CoreVideo
import UIKit

@MainActor
final class DemoScreen {
    private static var there: [DemoScreen] = []

    static func open(_ end: RemoteBytesEnd, _ opening: RemoteScreenOpening) {
        let new = DemoScreen(end, opening)
        there.append(new)
        end.onEnd = { [weak new] _ in there.removeAll { $0 === new } }
    }

    private static let display = RemoteScreenSize(2_880, 1_800)
    private let end: RemoteBytesEnd
    private let encoder = RemoteScreenEncoder(rate: 4_000_000)
    private var room: RemoteScreenSize
    private var pool: (size: RemoteScreenSize, pixels: CVPixelBuffer)?
    private var isMaking = false
    private let began = Date()
    private var clock: Timer?
    private var rule = RemoteHandsRule(), mayControl = false
    /// Where the pointer was told to be, and what else it was told.
    private var pointer: CGPoint?, isDown = false, note = "", scrolled = 0.0
    private static let size = RemoteScreenSize(1_440, 900)

    private init(_ end: RemoteBytesEnd, _ opening: RemoteScreenOpening) {
        self.end = end
        room = opening.room.bounded
        end.onWord = { [weak self] text in
            guard let self, let word = RemoteWire.read(RemoteScreenWord.self, from: Data(text.utf8)) else { return }
            switch word {
            case .room(let room): self.room = room.bounded
            case .again: encoder.startOver()
            case .hands(let hands): if mayControl { hands.flatMap { rule.heed($0, on: Self.size) }.forEach(act) }
            default: break
            }
        }
        end.say(RemoteScreenWord.displays([RemoteDisplay(id: 1, name: "Built-in Display", size: .init(1_440, 900))], shown: 1))
        clock = Timer.scheduledTimer(withTimeInterval: 1 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followControl()
                self?.next()
            }
        }
        next()
    }

    private func followControl() {
        guard PhoneDemo.mayControl != mayControl else { return }
        mayControl = PhoneDemo.mayControl
        end.say(RemoteScreenWord.control(mayControl ? .on : .off))
    }

    private func act(_ act: RemoteHandAct) {
        switch act {
        case .move(let to, _): pointer = CGPoint(x: to.x, y: to.y)
        case .button(_, let isDown, _, let at): (pointer, self.isDown) = (CGPoint(x: at.x, y: at.y), isDown)
        case .scroll(_, let y): scrolled = min(max(scrolled + Double(y), -260), 0)
        case .text(let text), .paste(let text, _): note = String((note + text).suffix(400))
        case .letter, .modifiers: break
        case .key(36, true): note += "\n"
        case .key(51, true): note = String(note.dropLast())
        case .key: break
        case .copy: end.say(RemoteScreenWord.copied("Seeds for spring", isLast: true))
        }
    }

    isolated deinit { clock?.invalidate() }

    private func next() {
        guard !isMaking, end.hasRoom, let pixels = pixels() else { return }
        draw(on: pixels)
        isMaking = encoder.encode(pixels) { picture in
            Task { @MainActor [weak self] in
                self?.isMaking = false
                if let data = picture?.data { self?.end.send(data) } else { self?.encoder.drop() }
            }
        }
    }

    private func pixels() -> CVPixelBuffer? {
        let size = Self.display.fitted(in: RemoteScreenSize(min(room.width, 1_920), min(room.height, 1_920)))
        if let pool, pool.size == size { return pool.pixels }
        var made: CVPixelBuffer?
        let about = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as [CFString: Any]
        guard CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, about as CFDictionary, &made) == kCVReturnSuccess, let made else { return nil }
        pool = (size, made)
        return made
    }

    // MARK: What is on it

    private func draw(on pixels: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        // As a display of 1440 by 900 points.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / 1_440, y: -CGFloat(height) / 900)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        fill(CGRect(x: 0, y: 0, width: 1_440, height: 900), 0xD9CDB8)
        fill(CGRect(x: 0, y: 0, width: 1_440, height: 26), 0xF7F2E6)
        write("Notes   File   Edit   View", 14, 4, 13, 0x1B1A18, .semibold)
        write(Date.now.formatted(date: .abbreviated, time: .shortened), 1_250, 5, 13, 0x1B1A18)
        window(CGRect(x: 120, y: 90, width: 700, height: 520), "Field Notes")
        fill(CGRect(x: 121, y: 124, width: 190, height: 485), 0xF1EADB)
        for (index, name) in ["Seeds for spring", "Bird list", "Tool shed", "Rain, by month"].enumerated() { write(name, 138, 144 + CGFloat(index) * 34 + scrolled / 8, 14, 0x1B1A18, index == 0 ? .semibold : .regular) }
        write("Seeds for spring", 340, 146, 24, 0x1B1A18, .bold)
        for (index, line) in ["Tomatoes go in at the end of March, on the sill.", "Beans straight into the bed, once it stays above ten degrees.", "Ask Ines for the yellow courgettes again.", "The south corner gets the peas this year."].enumerated() {
            write(line, 340, 194 + CGFloat(index) * 32, 15, 0x3A3833)
        }
        for (index, line) in note.split(separator: "\n", omittingEmptySubsequences: false).suffix(8).enumerated() { write(String(line.suffix(56)), 340, 334 + CGFloat(index) * 28, 15, 0x1B1A18, .semibold) }
        window(CGRect(x: 760, y: 330, width: 560, height: 420), "Aere")
        for (index, wide) in [340, 420, 280, 390].enumerated() { fill(CGRect(x: 790, y: 396 + CGFloat(index) * 40, width: CGFloat(wide), height: 12), index == 0 ? 0x1B1A18 : 0xC9BFAC, corner: 6) }
        // It wanders.
        let time = Date().timeIntervalSince(began), x = self.pointer?.x ?? 720 + 380 * sin(time * 0.45), y = self.pointer?.y ?? 440 + 210 * sin(time * 0.7)
        let pointer = UIBezierPath()
        for (index, point) in [(0, 0), (0, 21), (5, 16.5), (8.5, 24.5), (12, 23), (8.6, 15.4), (15, 15)].map({ CGPoint(x: x + $0.0, y: y + $0.1) }).enumerated() { index == 0 ? pointer.move(to: point) : pointer.addLine(to: point) }
        pointer.close()
        color(isDown ? 0xC8452F : 0x1B1A18).setFill()
        UIColor.white.setStroke()
        pointer.lineWidth = 1.5
        pointer.fill()
        pointer.stroke()
    }

    private func color(_ hex: Int) -> UIColor { UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }

    private func fill(_ rect: CGRect, _ hex: Int, corner: CGFloat = 0) {
        color(hex).setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: corner).fill()
    }

    private func window(_ rect: CGRect, _ title: String) {
        fill(rect.offsetBy(dx: 0, dy: 6).insetBy(dx: -3, dy: -3), 0xC4B8A2, corner: 14)
        fill(rect, 0xFFFDF8, corner: 12)
        for (index, hex) in [0xE5574C, 0xE9B44C, 0x6DAA5B].enumerated() { fill(CGRect(x: rect.minX + 14 + CGFloat(index) * 20, y: rect.minY + 11, width: 12, height: 12), hex, corner: 6) }
        write(title, rect.midX - 40, rect.minY + 8, 14, 0x3A3833, .semibold)
    }

    private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ hex: Int, _ weight: UIFont.Weight = .regular) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(hex)])
    }
}
