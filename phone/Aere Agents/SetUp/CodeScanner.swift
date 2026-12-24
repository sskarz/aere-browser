//
//  CodeScanner.swift
//  Aere Agents
//
//  The camera, looking for a setup code. What it reads is a link with a key in it: it goes to `PhoneMacs.setUp` and nowhere
//  else.
//

import AVFoundation
import Foundation
import SwiftUI
import UIKit
import Vision
import VisionKit

struct CodeScanner: View {
    /// There is none, or the app may not use it: the link can be pasted instead.
    @Binding var hasNoCamera: Bool
    let found: (String) -> Void
    @State private var mayLook = false

    var body: some View {
        ZStack {
            Color.codeBack
            if mayLook { ScannerView(found: found) }
        }
        .task {
            let mayLook = await AVCaptureDevice.requestAccess(for: .video) && DataScannerViewController.isSupported
            self.mayLook = mayLook
            hasNoCamera = !mayLook
        }
    }
}

private struct ScannerView: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) { if !scanner.isScanning { try? scanner.startScanning() } }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let found: (String) -> Void
        private var isDone = false
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !isDone, let text = code.payloadStringValue else { continue }
                isDone = true
                scanner.stopScanning()
                found(text)
            }
        }
    }
}
