//
//  PayTag.swift
//  Aere Agents
//
//  (2026-12-27) What pays for a model (`AgentPay`), as a small tag: the Mac's (`AgentPayTag`). Told apart by shape as well as words: a key is
//  filled and has a key on it, a balance has a dashed line, what is free has none.
//

import AereAgentKit
import SwiftUI

struct PayTag: View {
    let pay: AgentPay

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 3) {
            if pay.isKey { PenMark(.key, side: 12, weight: 2.8) }
            Text(verbatim: pay.name).lineLimit(1)
        }
        .font(.system(.caption2, design: .rounded, weight: .heavy))
        .foregroundStyle(pay.isKey ? Color.card : pay.isFree ? .inkSoft : .ink)
        .padding(.horizontal, pay.isFree ? 0 : 6)
        .padding(.vertical, 2.5)
        .background {
            if pay.isKey { shape.fill(Color.ink) } else if !pay.isFree { shape.strokeBorder(Color.ink, style: StrokeStyle(lineWidth: 1.4, dash: pay.isPerUse ? [3, 2.2] : [])) }
        }
        // Whole, whatever is cut beside it.
        .fixedSize()
        .id(pay)
        .transition(.opacity)
        .accessibilityLabel(pay.name)
    }
}

/// Over models that come together: who they come from, and what pays for them.
struct PayHeading: View {
    let name: String
    let pay: AgentPay?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let source = pay?.source.map { Text(verbatim: $0).font(.caption).soft().lineLimit(1).minimumScaleFactor(0.8) }
        VStack(alignment: .leading, spacing: 1) {
            ZStack(alignment: .leading) {
                // As high before it is known: the rows below stay where they are when it comes.
                PayTag(pay: AgentPay(.plan, " ")).hidden()
                HStack(spacing: 8) {
                    Text(verbatim: name).font(.system(.footnote, design: .rounded, weight: .heavy)).foregroundStyle(pay == nil ? Color.inkSoft : .ink).lineLimit(1)
                    if let pay {
                        PayTag(pay: pay)
                        Spacer(minLength: 4)
                        if !textSize.isAccessibilitySize { source }
                    }
                }
            }
            // Side by side very large letters cut both.
            if textSize.isAccessibilitySize { source }
        }
        .padding(.horizontal, 9)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
