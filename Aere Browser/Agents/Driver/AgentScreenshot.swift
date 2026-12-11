//
//  AgentScreenshot.swift
//  Aere Browser
//
//  (M18 Phase 1) `screenshot`: `WKWebView.takeSnapshot` of the visible page, or of one element (`ref`, scrolled into
//  view first when it is off screen), scaled down to at most 1,280 px wide. With `boxes`, the visible controls get
//  numbered boxes drawn natively on the picture (never in the page), listed as `AgentBox`es in the picture's pixels.
//

import AppKit
import Foundation
import WebKit

extension AgentDriver {
    func screenshot(_ id: AgentTabID, ref: AgentRef?, boxes: Bool) async throws -> AgentScreenshot {
        let (tab, state) = try await attachedTab(id)
        guard let webView = tab.webView else {
            throw AgentError(code: .pageError, message: "The tab has no page loaded.", nextStep: "Navigate it first.")
        }
        let zoom = webView.pageZoom * webView.magnification
        // The CSS rect (main frame viewport) to capture.
        var cssRect = CGRect(x: 0, y: 0, width: webView.bounds.width / zoom, height: webView.bounds.height / zoom)
        if let ref {
            let resolved = try await resolve(ref, in: tab)
            // Rect of the element in the main frame's viewport; when that is off screen (a frame below the fold has
            // its own, inner viewport that the element may be inside of), scroll it into view in its own frame, which
            // scrolls the parents too, and measure again.
            var visible = CGRect.null
            for attempt in 0..<2 {
                guard let box = try await callAgent("""
                    const el = __aereAgent.element(args.ref);
                    if (!el) { return null; }
                    if (args.scroll) { el.scrollIntoView({ block: 'center', inline: 'center' }); }
                    else {
                      const q = el.getBoundingClientRect();
                      if (q.bottom < 0 || q.right < 0 || q.top > innerHeight || q.left > innerWidth) { el.scrollIntoView({ block: 'center', inline: 'center' }); }
                    }
                    const r = el.getBoundingClientRect();
                    return { x: r.x, y: r.y, width: r.width, height: r.height };
                    """, in: tab, frame: resolved.frame, arguments: ["ref": resolved.localRef, "scroll": attempt == 1]) as? [String: Any] else {
                    throw staleError(ref, nearest: nil, prefix: resolved.frame.refPrefix)
                }
                let offset = try await frameOffset(resolved.frame, in: tab)
                let rect = CGRect(x: (box["x"] as? Double ?? 0) + offset.x, y: (box["y"] as? Double ?? 0) + offset.y,
                                  width: box["width"] as? Double ?? 0, height: box["height"] as? Double ?? 0)
                visible = rect.intersection(cssRect)
                if !visible.isNull, visible.width >= 1, visible.height >= 1 { break }
            }
            guard !visible.isNull, visible.width >= 1, visible.height >= 1 else {
                throw AgentError(code: .notInteractable, message: "\(ref) has no visible area to capture.",
                                 nextStep: "Scroll to it or read its text instead.")
            }
            cssRect = visible.integral.intersection(cssRect)
        }

        // The view rect (points) of that CSS rect.
        var viewRect = CGRect(x: cssRect.minX * zoom, y: cssRect.minY * zoom, width: cssRect.width * zoom,
                              height: cssRect.height * zoom)
        if !webView.isFlipped { viewRect.origin.y = webView.bounds.height - viewRect.maxY }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = viewRect
        configuration.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image { continuation.resume(returning: image) } else {
                    continuation.resume(throwing: AgentError(code: .pageError,
                        message: "The page couldn't be captured: \(error?.localizedDescription ?? "unknown error").",
                        nextStep: "Read the page instead."))
                }
            }
        }
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw AgentError(code: .internalError, message: "The capture had no picture.", nextStep: "Try again.")
        }

        var found: [(ref: String, rect: CGRect)] = []
        if boxes { found = try await controlBoxes(in: tab, state: state, within: cssRect) }
        let scale = min(1, CGFloat(Self.maxScreenshotWidth) / CGFloat(source.width))
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(source.height) * scale).rounded()))
        // Pixels per CSS px in the output.
        let perCSS = CGFloat(width) / max(cssRect.width, 1)
        var agentBoxes: [AgentBox] = []
        for (index, item) in found.enumerated() {
            let r = item.rect.intersection(cssRect)
            agentBoxes.append(AgentBox(number: index + 1, ref: AgentRef(rawValue: item.ref),
                                       x: Double((r.minX - cssRect.minX) * perCSS), y: Double((r.minY - cssRect.minY) * perCSS),
                                       width: Double(r.width * perCSS), height: Double(r.height * perCSS)))
        }
        // (Review round 2026-12-11, #1700) Scaling, the boxes and the PNG encoding run off the main actor.
        let drawn = boxes ? agentBoxes : []
        let rendered = await Task.detached(priority: .userInitiated) {
            Self.render(source, width: width, height: height, boxes: drawn)
        }.value
        guard let png = rendered else {
            throw AgentError(code: .internalError, message: "The capture couldn't be encoded.", nextStep: "Try again.")
        }
        return AgentScreenshot(png: png, pixelWidth: width, pixelHeight: height, boxes: boxes ? agentBoxes : nil)
    }

    /// The visible controls of every frame (main-frame CSS px), in reading order, inside `area`.
    private func controlBoxes(in tab: WebKitTab, state: AgentDriverTabState,
                              within area: CGRect) async throws -> [(ref: String, rect: CGRect)] {
        var handles = [AgentFrameHandle.main]
        handles += state.frames.values.sorted { $0.id < $1.id }.map { AgentFrameHandle(id: $0.id, info: $0.info) }
        var out: [(ref: String, rect: CGRect)] = []
        for handle in handles {
            guard let answer = try? await callAgent("return __aereAgent.boxes();", in: tab, frame: handle) as? [String: Any]
            else { continue }
            let offset = handle.id == 0 ? .zero : ((try? await frameOffset(handle, in: tab)) ?? .zero)
            for case let box as [String: Any] in (answer["boxes"] as? [Any]) ?? [] {
                guard let ref = box["ref"] as? String else { continue }
                let rect = CGRect(x: (box["x"] as? Double ?? 0) + offset.x, y: (box["y"] as? Double ?? 0) + offset.y,
                                  width: box["width"] as? Double ?? 0, height: box["height"] as? Double ?? 0)
                guard rect.intersects(area), rect.width >= 2, rect.height >= 2 else { continue }
                out.append((handle.refPrefix + ref, rect))
            }
        }
        return Array(out.prefix(200))
    }

    /// Scales `source` to `width` × `height`, draws the numbered boxes, answers PNG bytes.
    nonisolated static func render(_ source: CGImage, width: Int, height: Int, boxes: [AgentBox]) -> Data? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        if !boxes.isEmpty {
            // Flip so box coordinates (top-left origin) draw as given.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            let ink = CGColor(srgbRed: 0.85, green: 0.12, blue: 0.10, alpha: 1)
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
            for box in boxes {
                let rect = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
                context.setStrokeColor(ink)
                context.setLineWidth(2)
                context.stroke(rect.insetBy(dx: 1, dy: 1))
                let label = NSAttributedString(string: "\(box.number)", attributes: [.font: font, .foregroundColor: NSColor.white])
                let size = label.size()
                let tag = CGRect(x: rect.minX, y: max(0, rect.minY - size.height - 2), width: size.width + 6, height: size.height + 2)
                context.setFillColor(ink)
                context.fill(tag)
                label.draw(at: CGPoint(x: tag.minX + 3, y: tag.minY + 1))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let output = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
    }
}
