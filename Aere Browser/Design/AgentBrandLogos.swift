//
//  AgentBrandLogos.swift
//  Aere Browser
//
//  (2026-12-12, Sanskar: "hand-drawn versions of these harness / model provider logos in our Aere design language, in
//  their own colours. Make sure they're accurate.") The logos of the coding agents and the services they sign in to,
//  drawn the Aere way: each company's own mark (traced from its published logo, 24 × 24 units, absolute M / L / C / Z
//  only) is filled in its own colour a touch off its line, like a marker that missed, and outlined in ink with a
//  gentle wobble, so it reads as a sketch of the real thing rather than a new logo. Marks that are ink themselves
//  (GitHub Copilot, OpenCode, Cursor, OpenAI) are just drawn in ink with the wobble.
//
//    `AgentBrandLogo.draw(_:in:ctx:dark:)` draws one into a rect (any size; the outline goes below 22 pt).
//    `AgentBrandLogoView` is an NSView that shows one (Settings rows, onboarding cards, the Agent pane).
//
//  The marks are the companies' trademarks, shown only to name their own products (TRADEMARKS.md).
//

import AppKit
import CoreGraphics
import Foundation

nonisolated enum AgentBrandLogo: String, CaseIterable, Sendable {
    case claude, codex, antigravity, copilot, opencode, cursor, openai

    /// The mark for each coding agent Aere works with.
    static func forAgent(_ name: String) -> AgentBrandLogo? {
        switch name.lowercased() {
        case "claude", "claudecode", "claude code", "anthropic": .claude
        case "codex": .codex
        case "antigravity", "gemini", "geminicli": .antigravity
        case "copilot", "github copilot": .copilot
        case "opencode": .opencode
        case "cursor": .cursor
        case "chatgpt", "openai": .openai
        default: nil
        }
    }

    /// How it's filled.
    enum Paint {
        case color(UInt32)
        /// Stops along a line in the mark's 24-unit space.
        case gradient([(CGFloat, UInt32)], from: CGPoint, to: CGPoint)
        /// The ink colour (light / dark).
        case ink
    }

    var paint: Paint {
        switch self {
        case .claude: .color(0xD97757)
        case .codex: .gradient([(0, 0xB1A7FF), (0.5, 0x7A9DFF), (1, 0x3941FF)], from: CGPoint(x: 12, y: 3), to: CGPoint(x: 12, y: 21))
        // Google's Antigravity arch: green, blue, red and yellow at the top, blue down the right.
        case .antigravity: .gradient([(0, 0x00B95C), (0.28, 0x3186FF), (0.47, 0xFC413D), (0.6, 0xFBBC04), (0.8, 0x3186FF),
                                      (1, 0x749BFF)], from: CGPoint(x: 1, y: 18), to: CGPoint(x: 23, y: 12))
        case .copilot, .opencode, .cursor, .openai: .ink
        }
    }

    /// The traced mark (24 × 24, y down; filled even-odd).
    var pathData: String {
        switch self {
        case .claude:
            """
            M4.709 15.955L9.429 13.308 9.509 13.078 9.429 12.95 9.2 12.95 8.41 12.902 5.712 12.829 3.373 12.732 1.107 12\
            .61 0.536 12.489 0 11.784 0.055 11.432 0.535 11.111 1.221 11.171 2.741 11.274 5.019 11.432 6.671 11.529 9.12\
             11.784 9.509 11.784 9.564 11.627 9.43 11.529 9.327 11.432 6.969 9.836 4.417 8.148 3.081 7.176 2.357 6.685 1\
            .993 6.223 1.835 5.215 2.491 4.493 3.372 4.553 3.597 4.614 4.49 5.3 6.398 6.776 8.889 8.609 9.254 8.913 9.39\
            9 8.81 9.418 8.737 9.254 8.463 7.899 6.017 6.453 3.527 5.809 2.495 5.639 1.876C5.574 1.638 5.539 1.393 5.535\
             1.147L6.283 0.134 6.696 0 7.692 0.134 8.112 0.498 8.732 1.912 9.734 4.141 11.289 7.171 11.745 8.069 11.988 \
            8.901 12.079 9.156 12.237 9.156 12.237 9.01 12.365 7.304 12.602 5.209 12.832 2.514 12.912 1.754 13.288 0.844\
             14.035 0.352 14.619 0.632 15.099 1.317 15.032 1.761 14.746 3.612 14.187 6.515 13.823 8.457 14.035 8.457 14.\
            278 8.215 15.263 6.909 16.915 4.845 17.645 4.025 18.495 3.121 19.042 2.69 20.075 2.69 20.835 3.819 20.495 4.\
            985 19.431 6.332 18.55 7.474 17.286 9.174 16.496 10.534 16.569 10.644 16.757 10.624 19.613 10.018 21.156 9.7\
            38 22.997 9.423 23.83 9.811 23.921 10.206 23.593 11.013 21.624 11.499 19.315 11.961 15.876 12.774 15.834 12.\
            804 15.883 12.865 17.432 13.011 18.094 13.047 19.716 13.047 22.736 13.272 23.526 13.794 24 14.432 23.921 14.\
            917 22.706 15.537 21.066 15.148 17.237 14.238 15.925 13.909 15.743 13.909 15.743 14.019 16.836 15.087 18.842\
             16.897 21.351 19.227 21.478 19.805 21.156 20.26 20.816 20.211 18.611 18.554 17.76 17.807 15.834 16.187 15.7\
            06 16.187 15.706 16.357 16.15 17.006 18.495 20.527 18.617 21.607 18.447 21.96 17.839 22.173 17.171 22.051 15\
            .797 20.126 14.382 17.959 13.239 16.016 13.099 16.096 12.425 23.35 12.109 23.72 11.38 24 10.773 23.539 10.45\
            1 22.792 10.773 21.316 11.162 19.392 11.477 17.862 11.763 15.962 11.933 15.33 11.921 15.288 11.781 15.306 10\
            .347 17.273 8.167 20.218 6.441 22.063 6.027 22.227 5.31 21.857 5.377 21.195 5.778 20.606 8.166 17.57 9.606 1\
            5.688 10.536 14.602 10.53 14.444 10.475 14.444 4.132 18.56 3.002 18.706 2.515 18.25 2.576 17.504 2.807 17.26\
            1 4.715 15.949 4.709 15.955Z
            """
        case .codex:
            """
            M9.064 3.344C9.787 3.047 10.573 2.939 11.349 3.032 12.349 3.147 13.24 3.572 14.022 4.307 14.032 4.317 14.046\
             4.324 14.059 4.328 14.073 4.331 14.088 4.331 14.102 4.328 15.119 4.065 16.195 4.163 17.148 4.603L17.195 4.6\
            25 17.311 4.682C18.309 5.188 19.087 6.041 19.499 7.081 19.708 7.591 19.812 8.122 19.814 8.676 19.829 9.088 1\
            9.784 9.5 19.68 9.899 19.67 9.94 19.681 9.983 19.71 10.014 20.304 10.621 20.698 11.344 20.893 12.184 21.182 \
            13.609 20.886 14.894 20.006 16.038L19.87 16.204C19.287 16.871 18.522 17.354 17.669 17.592 17.631 17.603 17.6\
            01 17.631 17.588 17.668 17.397 18.219 17.205 18.691 16.848 19.162 15.948 20.349 14.626 21.008 13.137 21 11.9\
            5 20.994 10.898 20.56 9.98 19.698 9.952 19.672 9.912 19.663 9.875 19.674 9.487 19.799 9.095 19.817 8.671 19.\
            812 7.996 19.807 7.33 19.647 6.726 19.346 6.093 19.032 5.542 18.575 5.116 18.011 4.964 17.809 4.813 17.619 4\
            .702 17.394 4.55 17.085 4.427 16.764 4.332 16.433 4.132 15.681 4.127 14.89 4.318 14.135 4.324 14.117 4.326 1\
            4.098 4.324 14.079 4.321 14.06 4.311 14.044 4.297 14.031 3.835 13.563 3.482 13 3.263 12.38 3.117 11.998 3.03\
            3 11.596 3.012 11.188 2.976 10.651 3.023 10.111 3.153 9.588 3.49 8.476 4.135 7.603 5.086 6.97 5.298 6.829 5.\
            499 6.719 5.687 6.64 5.902 6.551 6.117 6.476 6.333 6.413 6.364 6.403 6.389 6.378 6.398 6.347 6.562 5.758 6.8\
            44 5.209 7.227 4.732 7.71 4.119 8.342 3.641 9.064 3.344ZM12.546 13.909C12.209 13.928 11.945 14.207 11.945 14\
            .545 11.945 14.883 12.209 15.162 12.546 15.181L16.182 15.181C16.418 15.194 16.641 15.076 16.763 14.874 16.88\
            5 14.672 16.885 14.418 16.763 14.216 16.641 14.014 16.418 13.896 16.182 13.909L12.546 13.909ZM8.462 9.23C8.2\
            82 8.937 7.902 8.84 7.603 9.01 7.305 9.18 7.195 9.557 7.356 9.861L8.628 12.085 7.362 14.221C7.183 14.523 7.2\
            83 14.914 7.585 15.093 7.887 15.272 8.278 15.172 8.457 14.87L9.911 12.415C10.028 12.218 10.03 11.974 9.916 1\
            1.775L8.462 9.23Z
            """
        case .antigravity:
            """
            M21.751 22.607C23.091 23.612 25.101 22.942 23.259 21.099 17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74 0.\
            815 21.1-1.195 23.109 0.982 23.611 2.322 22.606 7.514 19.089 7.179 12.892 12.037 12.892 16.894 12.892 16.559\
             19.089 21.751 22.607Z
            """
        case .copilot:
            """
            M19.245 5.364C20.567 6.724 21.122 8.58 21.355 11.181 21.977 11.181 22.555 11.316 22.947 11.835L23.677 12.799\
            C23.887 13.077 24 13.409 24 13.754L24 16.374C24 16.713 23.827 17.043 23.547 17.242 20.239 19.602 16.157 21.5\
             12 21.5 7.4 21.5 2.795 18.917 0.453 17.242 0.173 17.042 0.001 16.712 0 16.374L0 13.754C0 13.409 0.113 13.07\
            5 0.321 12.798L1.051 11.835C1.443 11.318 2.025 11.181 2.644 11.181L2.673 10.884C2.923 8.438 3.483 6.671 4.75\
            5 5.364 7.216 2.824 10.465 2.513 11.901 2.5L12.099 2.5C13.535 2.513 16.784 2.823 19.245 5.364ZM12.001 9.692C\
            11.717 9.692 11.388 9.708 11.039 9.742 10.916 10.189 10.734 10.592 10.469 10.85 9.419 11.873 8.153 12.03 7.4\
            75 12.03 6.837 12.03 6.169 11.9 5.624 11.566 5.108 11.731 4.612 11.969 4.58 12.562 4.538 13.523 4.517 14.484\
             4.517 15.446L4.515 15.926C4.513 16.489 4.51 17.052 4.502 17.616 4.504 17.942 4.706 18.246 5.012 18.381 7.49\
            4 19.483 9.842 20.038 12.002 20.038 14.158 20.038 16.506 19.483 18.987 18.381 19.292 18.247 19.491 17.948 19\
            .497 17.615 19.527 15.933 19.503 14.243 19.421 12.562 19.39 11.966 18.893 11.732 18.375 11.566 17.829 11.899\
             17.163 12.03 16.525 12.03 15.848 12.03 14.583 11.873 13.532 10.85 13.266 10.592 13.085 10.189 12.962 9.742 \
            12.642 9.71 12.322 9.693 12.002 9.692ZM9.476 13.705C10.015 13.705 10.452 14.131 10.452 14.655L10.452 16.408C\
            10.452 16.933 10.015 17.358 9.476 17.358 8.944 17.365 8.508 16.94 8.5 16.408L8.5 14.656C8.5 14.131 8.937 13.\
            705 9.476 13.705ZM14.476 13.705C15.015 13.705 15.452 14.131 15.452 14.655L15.452 16.408C15.452 16.933 15.015\
             17.358 14.476 17.358 13.944 17.365 13.508 16.94 13.5 16.408L13.5 14.656C13.5 14.131 13.937 13.705 14.476 13\
            .705ZM7.635 5.087C6.585 5.189 5.7 5.525 5.25 5.993 4.275 7.03 4.485 9.661 5.04 10.217 5.445 10.611 6.21 10.8\
            74 7.035 10.874L7.125 10.874C7.774 10.861 8.91 10.698 9.855 9.764 10.29 9.354 10.56 8.331 10.53 7.294 10.5 6\
            .46 10.26 5.774 9.9 5.481 9.51 5.145 8.625 4.999 7.635 5.087ZM14.1 5.481C13.74 5.773 13.5 6.461 13.47 7.294 \
            13.44 8.331 13.71 9.354 14.145 9.764 15.113 10.721 16.281 10.868 16.921 10.874L16.965 10.874C17.79 10.874 18\
            .555 10.611 18.96 10.217 19.515 9.661 19.725 7.03 18.75 5.993 18.3 5.525 17.415 5.189 16.365 5.087 15.375 4.\
            999 14.49 5.145 14.1 5.481ZM12 7.615C11.76 7.615 11.475 7.63 11.16 7.659 11.19 7.819 11.205 7.995 11.22 8.18\
            5L11.219 8.344C11.218 8.427 11.213 8.511 11.205 8.594 11.43 8.572 11.63 8.567 11.817 8.566L12.183 8.566C12.3\
            7 8.566 12.57 8.572 12.795 8.594 12.78 8.448 12.78 8.317 12.78 8.185 12.795 7.995 12.81 7.82 12.84 7.659 12.\
            561 7.632 12.281 7.617 12 7.615Z
            """
        case .opencode:
            // The ACP registry's `opencode/icon.svg` (16 units) scaled by 1.5: a frame around an open window.
            """
            M19.5 21L4.5 21 4.5 3 19.5 3 19.5 21ZM15.75 6.6L8.25 6.6 8.25 17.4 15.75 17.4 15.75 6.6Z
            """
        case .cursor:
            """
            M22.106 5.68L12.5 0.135C12.191-0.043 11.811-0.043 11.502 0.135L1.893 5.68C1.634 5.83 1.474 6.107 1.474 6.406\
            L1.474 17.592C1.474 17.892 1.634 18.169 1.894 18.319L11.501 23.866C11.81 24.044 12.19 24.044 12.499 23.866L2\
            2.107 18.319C22.367 18.169 22.527 17.892 22.527 17.592L22.527 6.407C22.526 6.107 22.366 5.831 22.107 5.681ZM\
            21.503 6.856L12.228 22.92C12.165 23.028 12 22.984 12 22.859L12 12.34C12 12.13 11.887 11.935 11.705 11.83L2.5\
            95 6.57C2.488 6.508 2.532 6.342 2.657 6.342L21.207 6.342C21.471 6.342 21.635 6.628 21.503 6.856Z
            """
        case .openai:
            """
            M9.205 8.658L9.205 6.398C9.205 6.208 9.277 6.065 9.443 5.97L13.986 3.354C14.605 2.997 15.342 2.831 16.103 2.\
            831 18.957 2.831 20.765 5.043 20.765 7.397 20.765 7.564 20.765 7.754 20.741 7.944L16.031 5.185C15.77 5.019 1\
            5.436 5.019 15.175 5.185L9.205 8.658ZM19.814 17.458L19.814 12.06C19.814 11.727 19.671 11.49 19.385 11.323L13\
            .415 7.85 15.365 6.732C15.509 6.637 15.697 6.637 15.841 6.732L20.384 9.349C21.693 10.109 22.573 11.727 22.57\
            3 13.297 22.573 15.105 21.503 16.77 19.813 17.46ZM7.802 12.703L5.852 11.561C5.685 11.466 5.613 11.323 5.613 \
            11.133L5.613 5.899C5.613 3.354 7.563 1.427 10.204 1.427 11.204 1.427 12.131 1.76 12.916 2.355L8.23 5.067C7.9\
            45 5.233 7.802 5.471 7.802 5.804L7.802 12.702ZM12 15.128L9.205 13.558 9.205 10.228 12 8.658 14.795 10.228 14\
            .795 13.558 12 15.128ZM13.796 22.358C12.796 22.358 11.869 22.026 11.084 21.431L15.77 18.719C16.055 18.553 16\
            .198 18.315 16.198 17.982L16.198 11.084 18.172 12.226C18.339 12.321 18.41 12.464 18.41 12.654L18.41 17.887C1\
            8.41 20.432 16.436 22.359 13.796 22.359ZM8.159 17.055L3.615 14.438C2.307 13.677 1.427 12.06 1.427 10.49 1.42\
            1 8.665 2.521 7.019 4.21 6.327L4.21 11.75C4.21 12.083 4.353 12.321 4.638 12.488L10.585 15.937 8.635 17.055C8\
            .491 17.15 8.303 17.15 8.159 17.055ZM7.897 20.955C5.209 20.955 3.235 18.934 3.235 16.436 3.235 16.246 3.259 \
            16.056 3.282 15.866L7.968 18.576C8.254 18.743 8.539 18.743 8.824 18.576L14.794 15.128 14.794 17.388C14.794 1\
            7.578 14.724 17.721 14.557 17.816L10.014 20.432C9.395 20.789 8.658 20.955 7.897 20.955ZM13.796 23.785C16.622\
             23.785 19.057 21.797 19.623 19.029 22.287 18.339 24 15.84 24 13.296 24 11.631 23.287 10.014 22.002 8.848 22\
            .121 8.348 22.192 7.849 22.192 7.35 22.192 3.949 19.433 1.403 16.246 1.403 15.604 1.403 14.986 1.498 14.366 \
            1.713 13.256 0.62 11.763 0.006 10.205 0 7.379 0 4.943 1.988 4.378 4.757 1.713 5.447 0 7.945 0 10.49 0 12.156\
             0.713 13.773 1.998 14.938 1.879 15.438 1.808 15.938 1.808 16.437 1.808 19.838 4.567 22.383 7.754 22.383 8.3\
            96 22.383 9.014 22.288 9.634 22.074 10.744 23.167 12.238 23.782 13.796 23.787Z
            """
        }
    }

    // MARK: Path

    /// The mark as a path in `rect`, every point nudged by a smooth hand wobble (`seed` picks the wobble; `amount` in
    /// mark units).
    func path(in rect: CGRect, seed: Int, amount: CGFloat = 0.22) -> CGPath {
        let scale = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        let s = CGFloat(seed)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = amount * sin(y * 0.9 + s * 1.7) + amount * 0.5 * sin(x * 2.3 + s)
            let dy = amount * cos(x * 0.8 + s * 2.1) + amount * 0.5 * cos(y * 2.1 + s * 0.7)
            return CGPoint(x: origin.x + (x + dx) * scale, y: origin.y + (y + dy) * scale)
        }
        let path = CGMutablePath()
        var command: Character = "M"
        var numbers: [CGFloat] = []
        func flush() {
            let arity: Int = switch command { case "M", "L": 2; case "C": 6; default: 0 }
            guard arity > 0 else { return }
            var i = 0
            while i + arity <= numbers.count {
                let n = numbers[i..<(i + arity)].map { $0 }
                switch command {
                case "M":
                    path.move(to: point(n[0], n[1]))
                    command = "L"   // Pairs after a move are lines.
                case "L": path.addLine(to: point(n[0], n[1]))
                default: path.addCurve(to: point(n[4], n[5]), control1: point(n[0], n[1]), control2: point(n[2], n[3]))
                }
                i += arity
            }
            numbers = []
        }
        var token = ""
        func endNumber() {
            if let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
        }
        for ch in pathData {
            switch ch {
            case "M", "L", "C", "Z":
                endNumber()
                flush()
                if ch == "Z" { path.closeSubpath() }
                command = ch
            case "-":
                endNumber()
                token = "-"
            case " ", ",":
                endNumber()
            case ".":
                // "0.5.25" is two numbers.
                if token.contains(".") { endNumber() }
                token.append(ch)
            default:
                token.append(ch)
            }
        }
        endNumber()
        flush()
        return path
    }

    // MARK: Drawing

    /// Draws the mark in `rect` (y down: call it in a flipped view or with a flipped context).
    func draw(in rect: CGRect, ctx: CGContext, dark: Bool) {
        let size = min(rect.width, rect.height)
        let seed = AereTheme.seed(for: "aere.logo.\(rawValue)")
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        // The fill, a touch down and right of the line, like a marker that missed it.
        let nudge = size * 0.03
        let fill = path(in: rect.offsetBy(dx: nudge, dy: nudge), seed: seed &+ 3)
        ctx.saveGState()
        ctx.addPath(fill)
        switch paint {
        case .color(let hex):
            ctx.setFillColor(Self.color(hex))
            ctx.fillPath(using: .evenOdd)
        case .ink:
            ctx.setFillColor(ink)
            ctx.fillPath(using: .evenOdd)
        case .gradient(let stops, let from, let to):
            ctx.clip(using: .evenOdd)
            let scale = size / 24
            let origin = CGPoint(x: rect.midX - 12 * scale + nudge, y: rect.midY - 12 * scale + nudge)
            let colors = stops.map { Self.color($0.1) } as CFArray
            var locations = stops.map(\.0)
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: &locations) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: origin.x + from.x * scale, y: origin.y + from.y * scale),
                                       end: CGPoint(x: origin.x + to.x * scale, y: origin.y + to.y * scale),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        ctx.restoreGState()
        // The ink line, on its own wobble (coloured marks only; small ones stay a clean fill).
        if case .ink = paint { return }
        guard size >= 22 else { return }
        ctx.saveGState()
        ctx.addPath(path(in: rect, seed: seed &+ 7))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(max(1, size / 34))
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Shows one agent logo (`aere.logo.<name>` when given an identifier).
final class AgentBrandLogoView: NSView {
    var logo: AgentBrandLogo? {
        didSet {
            guard logo != oldValue else { return }
            needsDisplay = true
            isHidden = logo == nil
            superview?.needsLayout = true
        }
    }

    init(logo: AgentBrandLogo?, size: CGFloat = 24) {
        self.logo = logo
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isHidden = logo == nil
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { frame.size }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let logo, let ctx = NSGraphicsContext.current?.cgContext else { return }
        logo.draw(in: bounds.insetBy(dx: 1, dy: 1), ctx: ctx, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}
