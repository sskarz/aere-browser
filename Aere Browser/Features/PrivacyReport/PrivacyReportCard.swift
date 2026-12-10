//
//  PrivacyReportCard.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) The Privacy Report card, Safari's report drawn in Scribble: the last 30 days'
//  total, a hand-drawn bar per day (ink outline, checker fill; today underlined in the one red accent), the trackers
//  blocked most with the sites they were seen on, and the sites with the most trackers.
//
//  Ids: `aere.privacyReportCard` (value "loading" / "ready" / "empty" / "incognito"), `aere.privacyReportTotal`
//  (value = blocked requests), `aere.privacyReportSummary` (value = distinct trackers), `aere.privacyReportDays`
//  (value = the 30 day counts, oldest first, comma separated), `aere.privacyReportTracker.<n>` (value
//  "<tracker>|<count>|<site>,<site>…"), `aere.privacyReportSite.<n>` (value "<site>|<count>|<trackers>"),
//  `aere.privacyReportEmpty`.
//

import AppKit
import Foundation
import SwiftUI

final class PrivacyReportCard: OverlayCardView {
    static let listedRows = 5

    private let totalLabel = PrivacyReportLabel.make("Reading the last 30 days…", size: 15, swatch: .ink, weight: .semibold)
    private let summaryLabel = PrivacyReportLabel.make("", size: 11.5)
    private let bars = PrivacyReportBarsView()
    private let trackersCaption = ScribbleLabels.body("Trackers blocked most", size: 11, weight: .semibold)
    private let sitesCaption = ScribbleLabels.body("Sites with the most trackers", size: 11, weight: .semibold)
    private let emptyLabel = ScribbleLabels.body("", size: 12)
    private var trackerRows: [(name: PrivacyReportLabel, detail: NSTextField)] = []
    private var siteRows: [(name: PrivacyReportLabel, detail: NSTextField)] = []
    private(set) var summary: PrivacyReportSummary?

    init() {
        super.init(identifier: "aere.privacyReportCard", title: "Privacy Report")
        setAccessibilityValue("loading")
        ScribbleLabels.identify(totalLabel, "aere.privacyReportTotal")
        ScribbleLabels.identify(summaryLabel, "aere.privacyReportSummary")
        ScribbleLabels.identify(emptyLabel, "aere.privacyReportEmpty")
        for label in [totalLabel, summaryLabel, emptyLabel] { label.setAccessibilityElement(true) }
        // A huge total wraps instead of losing the end of its sentence to an ellipsis.
        totalLabel.lineBreakMode = .byWordWrapping
        totalLabel.maximumNumberOfLines = 2
        summaryLabel.lineBreakMode = .byWordWrapping
        summaryLabel.maximumNumberOfLines = 2
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.isHidden = true
        trackersCaption.isHidden = true
        sitesCaption.isHidden = true
        [totalLabel, summaryLabel, bars, trackersCaption, sitesCaption, emptyLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A private window: no report is kept for it.
    func showIncognito() {
        setAccessibilityValue("incognito")
        totalLabel.stringValue = "No report in private windows"
        totalLabel.reportValue = "0"
        summaryLabel.stringValue = ""
        emptyLabel.stringValue = "Private windows keep no Privacy Report. Trackers are still blocked here; nothing about "
            + "the sites you visit is written down."
        emptyLabel.isHidden = false
        bars.isHidden = true
        relayout()
    }

    func show(_ summary: PrivacyReportSummary) {
        self.summary = summary
        setAccessibilityValue(summary.total == 0 ? "empty" : "ready")
        let total = summary.total
        totalLabel.stringValue = total == 0 ? "Nothing blocked in the last 30 days"
            : "\(total.formatted()) tracker \(total == 1 ? "request" : "requests") blocked in the last 30 days"
        totalLabel.reportValue = String(total)
        let trackers = summary.trackers.count
        let sites = summary.sites.count
        summaryLabel.stringValue = total == 0 ? ""
            : "\(trackers) \(trackers == 1 ? "tracker was" : "different trackers were") kept from following you across "
                + "\(sites) \(sites == 1 ? "site" : "sites")."
        summaryLabel.reportValue = String(trackers)
        emptyLabel.stringValue = "Trackers the content blocker stops on the sites you visit show up here for 30 days."
        emptyLabel.isHidden = total != 0
        bars.isHidden = false
        bars.days = summary.days.map(\.count)
        bars.setAccessibilityValue(summary.days.map { String($0.count) }.joined(separator: ","))

        for row in trackerRows + siteRows { row.name.removeFromSuperview(); row.detail.removeFromSuperview() }
        trackerRows = summary.trackers.prefix(Self.listedRows).enumerated().map { index, tracker in
            let name = PrivacyReportLabel.make("\(tracker.name)  ·  \(tracker.count.formatted())", size: 12.5, swatch: .ink,
                                               weight: .medium)
            // A long tracker name is cut in the middle, so the count after it stays visible.
            name.lineBreakMode = .byTruncatingMiddle
            ScribbleLabels.identify(name, "aere.privacyReportTracker.\(index)", label: tracker.name)
            name.setAccessibilityElement(true)
            name.reportValue = "\(tracker.name)|\(tracker.count)|\(tracker.sites.joined(separator: ","))"
            let shown = tracker.sites.prefix(3).joined(separator: ", ")
            let more = tracker.sites.count > 3 ? " and \(tracker.sites.count - 3) more" : ""
            let detail = ScribbleLabels.body("Seen on \(shown)\(more)", size: 11)
            return (name, detail)
        }
        siteRows = summary.sites.prefix(Self.listedRows).enumerated().map { index, site in
            let name = PrivacyReportLabel.make(site.name, size: 12.5, swatch: .ink, weight: .medium)
            ScribbleLabels.identify(name, "aere.privacyReportSite.\(index)", label: site.name)
            name.setAccessibilityElement(true)
            name.reportValue = "\(site.name)|\(site.count)|\(site.trackers)"
            let detail = ScribbleLabels.body("\(site.trackers) \(site.trackers == 1 ? "tracker" : "trackers"), "
                                             + "\(site.count.formatted()) \(site.count == 1 ? "request" : "requests") blocked",
                                             size: 11)
            return (name, detail)
        }
        for row in trackerRows + siteRows { addSubview(row.name); addSubview(row.detail) }
        trackersCaption.isHidden = trackerRows.isEmpty
        sitesCaption.isHidden = siteRows.isEmpty
        relayout()
    }

    private func relayout() {
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    // MARK: Layout

    private let width: CGFloat = 440
    private let barsHeight: CGFloat = 72
    private let rowHeight: CGFloat = 36

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let w = min(width, maxWidth)
        let contentWidth = w - 2 * Self.padding - AereTheme.shadowOffset - 2
        let body = layoutBody(x: 0, top: 0, width: contentWidth, apply: false)
        return NSSize(width: w, height: 16 + titleLabel.fittingSize.height + 14 + body + Self.padding + AereTheme.shadowOffset + 2)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        _ = layoutBody(x: rect.minX, top: rect.minY, width: rect.width, apply: true)
    }

    private func layoutBody(x: CGFloat, top: CGFloat, width: CGFloat, apply: Bool) -> CGFloat {
        var y = top
        func place(_ view: NSView, height: CGFloat, gap: CGFloat, indent: CGFloat = 0) {
            if apply { view.frame = NSRect(x: x + indent, y: y, width: width - indent, height: height) }
            y += height + gap
        }
        func fit(_ label: NSTextField) -> CGFloat {
            label.preferredMaxLayoutWidth = width
            return label.isHidden || label.stringValue.isEmpty ? 0 : label.fittingSize.height
        }
        place(totalLabel, height: fit(totalLabel), gap: 4)
        let summaryHeight = fit(summaryLabel)
        place(summaryLabel, height: summaryHeight, gap: summaryHeight > 0 ? 10 : 6)
        if !bars.isHidden { place(bars, height: barsHeight, gap: 12) }
        if !emptyLabel.isHidden { place(emptyLabel, height: fit(emptyLabel), gap: 4) }
        for (caption, rows) in [(trackersCaption, trackerRows), (sitesCaption, siteRows)] where !rows.isEmpty {
            place(caption, height: caption.fittingSize.height, gap: 4)
            for row in rows {
                if apply {
                    let nameHeight = row.name.fittingSize.height
                    row.name.frame = NSRect(x: x, y: y, width: width, height: nameHeight)
                    row.detail.frame = NSRect(x: x + 12, y: y + nameHeight, width: width - 12,
                                              height: row.detail.fittingSize.height)
                }
                y += rowHeight
            }
            y += 8
        }
        return y - top
    }
}

/// One hand-drawn bar per day, oldest left. Bars are ink outlines with a checker fill scaled to the busiest day; a
/// quiet day is a short ink tick on the baseline. Today's bar gets the red accent underline.
final class PrivacyReportBarsView: FlippedDrawnView {
    var days: [Int] = [] { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.privacyReportDays", label: "Blocked trackers per day")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    convenience init() { self.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !days.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let peak = max(1, days.max() ?? 1)
        let slot = bounds.width / CGFloat(days.count)
        let barWidth = max(3, slot - 3)
        let baseline = bounds.height - 8
        let usable = baseline - 4
        for (index, count) in days.enumerated() {
            let x = CGFloat(index) * slot + (slot - barWidth) / 2
            let seed = AereTheme.seed(for: "privacy-report-bar-\(index)")
            if count == 0 {
                ctx.addPath(ScribblePen.roughRoundedRect(CGRect(x: x, y: baseline - 2, width: barWidth, height: 2), radius: 1,
                                                         seed: seed, wobble: 0.3, outline: true).cgPath)
                ctx.setStrokeColor(ink.copy(alpha: 0.35) ?? ink)
                ctx.setLineWidth(1)
                ctx.strokePath()
                continue
            }
            let height = max(6, usable * CGFloat(count) / CGFloat(peak))
            let bar = CGRect(x: x, y: baseline - height, width: barWidth, height: height)
            let fill = ScribblePen.roughRoundedRect(bar, radius: 2, seed: seed, wobble: 0.4, outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: fill, color: ink, cell: AereTheme.checkerCell)
            ctx.addPath(ScribblePen.roughRoundedRect(bar, radius: 2, seed: seed, wobble: 0.4, outline: true).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.2)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        // Today: the one red accent, a marker stroke under the last bar.
        let todayX = CGFloat(days.count - 1) * slot
        ctx.addPath(ScribblePen.underline(in: CGRect(x: todayX, y: baseline + 1, width: slot, height: 5),
                                          seed: AereTheme.seed(for: "privacy-report-today")).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
    }
}

/// A card label whose accessibility value is the report's figure (`NSTextField` answers its text otherwise).
final class PrivacyReportLabel: NSTextField {
    var reportValue: String?

    override func accessibilityValue() -> String? { reportValue ?? super.accessibilityValue() }

    static func make(_ text: String, size: CGFloat = 12, swatch: AereTheme.Swatch = .inkSecondary,
                     weight: NSFont.Weight = .regular) -> PrivacyReportLabel {
        let label = PrivacyReportLabel(labelWithString: text)
        label.font = AereTheme.nsBodyFont(size: size, weight: weight)
        label.textColor = swatch.nsColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}
