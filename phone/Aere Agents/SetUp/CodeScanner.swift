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
    let found: (String) -> Void
    @State private var mayLook: Bool?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if mayLook == true, DataScannerViewController.isSupported {
                ScannerView(found: found)
            } else if mayLook == nil {
                Color.codeBack
            } else {
                VStack(spacing: 14) {
                    Text(DataScannerViewController.isSupported ? "The app may not use the camera. You can change that in Settings, or paste the link instead." : "There is no camera to scan with here. Paste the link instead.")
                        .multilineTextAlignment(.center)
                    if DataScannerViewController.isSupported, let settings = URL(string: UIApplication.openSettingsURLString) { Button("Open Settings") { openURL(settings) }.buttonStyle(.inkSmall) }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.codeBack)
            }
        }
        .task { mayLook = await AVCaptureDevice.requestAccess(for: .video) }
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
