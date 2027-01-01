//
//  MessageFiles.swift
//  Aere Agents
//
//  (iPhone, 2026-12-25) Photos and files that go with a message (docs/features/chat-media.md, "From the iPhone"): where they are picked, how
//  they lie in the message box, and how they look on their way. The copies are the kit's (`PhoneFiles`).
//

import AereAgentKit
import AerePhoneKit
import AVFoundation
import Foundation
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A box to write in.
enum MessageBox: Hashable, Codable {
    case new
    /// The name of a new project.
    case newProject
    /// Of a new thread.
    case thread(mac: UUID, project: UUID)
    /// `chat` nil: a project's coordinator, also before it has one.
    case chat(mac: UUID, project: UUID, UUID?)
}

/// Where something for a message comes from.
enum FileSource: Hashable { case photos, camera, files }

extension AppModel {
    func files(in box: MessageBox) -> [PhoneFile] {
        switch box {
        case .new, .newProject, .thread: self[box].files ?? []
        case .chat(let mac, let project, let chat): shown[mac]?.draftFiles(project: project, chat: chat) ?? []
        }
    }

    func setFiles(_ files: [PhoneFile], in box: MessageBox) {
        switch box {
        case .new, .newProject, .thread:
            if !files.isEmpty { holdAddressee(in: box) }
            self[box].files = files.isEmpty ? nil : files
        case .chat(let mac, let project, let chat): shown[mac]?.setDraftFiles(files, project: project, chat: chat)
        }
    }

    /// Also those that are still being copied.
    func hasFiles(in box: MessageBox) -> Bool { !files(in: box).isEmpty || coming[box]?.isEmpty == false }

    /// How many more it takes.
    func room(in box: MessageBox) -> Int { max(0, RemoteWire.maxSentFiles - files(in: box).count - (coming[box]?.count ?? 0)) }

    /// iOS's own page for it opens.
    func pickFiles(from source: FileSource, for box: MessageBox) {
        Keyboard.putAway()
        picksFor = box
        guard source == .camera else { return picksFrom = source }
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) { picksFrom = .camera } else { editProblem = "Allow the camera for Aere Agents in Settings." }
        }
    }

    /// Their places are in the box at once, and they fill in the order they were picked.
    func add(_ picked: [PickedFile], to box: MessageBox) {
        let all = picked.prefix(room(in: box)).map { (id: UUID(), what: $0) }, copies = shown.files, moves = Feel.quiet.moving(UIAccessibility.isReduceMotionEnabled) ?? .fade
        if picked.count > all.count { say("One message takes \(RemoteWire.maxSentFiles) files.") }
        guard !all.isEmpty else { return }
        withAnimation(moves) { coming[box, default: []] += all.map(\.id) }
        for (id, what) in all {
            Task {
                let found = await what.copy(as: id, in: copies)
                // Taken out meanwhile. (Its box can be another one by now: `takeBack`.)
                guard let box = coming.first(where: { $0.value.contains(id) })?.key else { return copies.remove((try? found.get()).map { [$0] } ?? []) }
                copied[id] = found
                fill(box)
            }
        }
    }

    /// A video that has to come from iCloud first holds up those after it, until it is there or taken out.
    private func fill(_ box: MessageBox) {
        while let first = coming[box]?.first, let found = copied.removeValue(forKey: first) {
            withAnimation(Feel.quiet.moving(UIAccessibility.isReduceMotionEnabled) ?? .fade) {
                _ = coming[box]?.removeFirst()
                if case .success(let file) = found { setFiles(files(in: box) + [file], in: box) }
            }
            if case .failure(let problem) = found { say(problem.name == nil && problem.problem == .unreadable ? "Not every photo could be read." : problem.problem.words(problem.name)) }
        }
    }

    /// Below what wasn't read yet, and each only once.
    private func say(_ problem: String) {
        guard editProblem?.components(separatedBy: "\n").contains(problem) != true else { return }
        editProblem = [editProblem, problem].compactMap(\.self).joined(separator: "\n")
    }

    func takeOut(_ id: UUID, of box: MessageBox) {
        let all = files(in: box)
        withAnimation(Feel.quiet.moving(UIAccessibility.isReduceMotionEnabled) ?? .fade) {
            coming[box]?.removeAll { $0 == id }
            if all.contains(where: { $0.id == id }) { setFiles(all.filter { $0.id != id }, in: box) }
        }
        shown.files.remove(all.filter { $0.id == id } + [copied.removeValue(forKey: id)].compactMap { try? $0?.get() })
        fill(box)
    }
}

// MARK: - Picking

/// iOS's own pages for photos, the camera and files. One place for all boxes: a box can go while they are open.
struct FilePickers: View {
    private let app = AppModel.shared
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Color.clear
            // (As they are: iOS would make another film of a video first.)
            .photosPicker(isPresented: from(.photos), selection: $photos, maxSelectionCount: max(1, app.picksFor.map(app.room) ?? 1), selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: photos) {
                guard !photos.isEmpty else { return }
                add(photos.map(PickedFile.photo))
                photos = []
            }
            .background { Color.clear.fileImporter(isPresented: from(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) { if case .success(let files) = $0 { add(files.map(PickedFile.file)) } } }
            .fullScreenCover(isPresented: from(.camera)) { Camera { add([.shot($0)]) }.ignoresSafeArea() }
    }

    private func from(_ source: FileSource) -> Binding<Bool> { Binding { app.picksFrom == source } set: { if !$0, app.picksFrom == source { app.picksFrom = nil } } }
    private func add(_ picked: [PickedFile]) { if let box = app.picksFor { app.add(picked, to: box) } }
}

private struct Camera: UIViewControllerRepresentable {
    let took: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isHere: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {
        context.coordinator.done = {
            if let image = $0 { took(image) }
            dismiss()
        }
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var done: (UIImage?) -> Void = { _ in }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { done(info[.originalImage] as? UIImage) }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}

extension FileSource {
    /// Those there are here (a simulator has no camera).
    static var all: [FileSource] { Camera.isHere ? [.photos, .camera, .files] : [.photos, .files] }
    var name: String {
        switch self {
        case .photos: "Images"
        case .camera: "Camera"
        case .files: "Files"
        }
    }
    var icon: PenIcon {
        switch self {
        case .photos: .picture
        case .camera: .camera
        case .files: .file
        }
    }
}

// MARK: - Taking a copy

/// A picked file that can't go along. Nil: iOS doesn't say how a photo is called.
nonisolated struct NotTaken: Error {
    let problem: PhoneFiles.Problem
    let name: String?
}

/// As the person picked it.
nonisolated enum PickedFile: Sendable {
    case photo(PhotosPickerItem), file(URL), shot(UIImage), pasted(Data, ending: String)

    @concurrent func copy(as id: UUID, in copies: PhoneFiles) async -> Result<PhoneFile, NotTaken> {
        var name: String?
        do {
            switch self {
            case .photo(let item):
                guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else { throw PhoneFiles.Problem.unreadable }
                name = photo.file.lastPathComponent
                defer { try? FileManager.default.removeItem(at: photo.file.deletingLastPathComponent()) }
                if let new = try await PhotoMaker.shared.photo(photo.file, as: id, in: copies) { return .success(new) }
                return .success(try await Self.whole(photo.file, as: id, in: copies))
            case .shot(let image):
                guard let data = image.jpegData(compressionQuality: 0.95), let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw PhoneFiles.Problem.unreadable }
                return .success(try PhotoMaker.photo(source, name: "Photo", as: id, in: copies))
            case .pasted(let data, let ending):
                let folder = FileManager.default.temporaryDirectory.appending(path: "pasted-\(UUID())", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = folder.appending(path: "Pasted Photo.\(ending)")
                try data.write(to: file)
                if let new = try await PhotoMaker.shared.photo(file, as: id, in: copies) { return .success(new) }
                return .success(try await Self.whole(file, as: id, in: copies))
            case .file(let file):
                name = file.lastPathComponent
                let isOpen = file.startAccessingSecurityScopedResource()
                defer { if isOpen { file.stopAccessingSecurityScopedResource() } }
                // One in iCloud may have to come first.
                let folder = FileManager.default.temporaryDirectory.appending(path: "picked-\(UUID())", directoryHint: .isDirectory), to = folder.appending(path: file.lastPathComponent)
                defer { try? FileManager.default.removeItem(at: folder) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var problem: NSError?, isCopied = false
                NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &problem) { isCopied = (try? FileManager.default.copyItem(at: $0, to: to)) != nil }
                guard isCopied else { throw PhoneFiles.Problem.unreadable }
                return .success(try await Self.whole(to, as: id, in: copies))
            }
        } catch { return .failure(NotTaken(problem: error as? PhoneFiles.Problem ?? .unreadable, name: name)) }
    }

    /// As it is, with a small picture where there can be one.
    private static func whole(_ file: URL, as id: UUID, in copies: PhoneFiles) async throws -> PhoneFile {
        var size: CGSize?, small: Data?
        switch AgentMediaType(fileName: file.lastPathComponent)?.kind {
        case .picture?:
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = PhotoMaker.smaller(source, 1_000) else { break }
            (size, small) = (upright(source), PhotoMaker.jpeg(image, 0.8))
        case .video?:
            let video = AVURLAsset(url: file), maker = AVAssetImageGenerator(asset: video)
            maker.appliesPreferredTrackTransform = true
            maker.maximumSize = CGSize(width: 1_000, height: 1_000)
            guard let track = try? await video.loadTracks(withMediaType: .video).first, let (own, turn) = try? await track.load(.naturalSize, .preferredTransform) else { break }
            let turned = CGRect(origin: .zero, size: own).applying(turn)
            size = turned.size
            small = try? await PhotoMaker.jpeg(maker.image(at: .zero).image, 0.8)
        default: break
        }
        return try copies.add(file, as: id, name: file.lastPathComponent, moves: true, size: size, small: small)
    }

    private static func upright(_ source: CGImageSource) -> CGSize? {
        guard let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = all[kCGImagePropertyPixelWidth] as? Double, let height = all[kCGImagePropertyPixelHeight] as? Double else { return nil }
        // From 5 on it lies on its side.
        return (all[kCGImagePropertyOrientation] as? Int ?? 1) > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

}

/// One photo at a time: unpacked they are large.
private actor PhotoMaker {
    static let shared = PhotoMaker()

    /// Nil: it goes as it is.
    func photo(_ file: URL, as id: UUID, in copies: PhoneFiles) throws -> PhoneFile? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), !Self.stays(type, file) else { return nil }
        return try Self.photo(source, name: file.deletingPathExtension().lastPathComponent, as: id, in: copies)
    }

    /// Screenshots, and pictures that move.
    nonisolated private static func stays(_ type: UTType, _ file: URL) -> Bool {
        [.png, .gif, .webP].contains(type) && ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max) <= 10 * 1024 * 1024
    }

    /// As every agent can read it, without the place where it was taken.
    nonisolated static func photo(_ source: CGImageSource, name: String, as id: UUID, in copies: PhoneFiles) throws -> PhoneFile {
        guard let image = smaller(source, 3_000), let data = jpeg(image, 0.85) else { throw PhoneFiles.Problem.unreadable }
        return try copies.add(data, as: id, name: name + ".jpg", size: CGSize(width: image.width, height: image.height), small: smaller(source, 1_000).flatMap { jpeg($0, 0.8) })
    }

    /// Upright, and no longer than `most`.
    nonisolated static func smaller(_ source: CGImageSource, _ most: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: most] as CFDictionary)
    }

    nonisolated static func jpeg(_ image: CGImage, _ quality: Double) -> Data? {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: quality, kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)] as CFDictionary)
        return CGImageDestinationFinalize(to) ? data as Data : nil
    }
}

/// A photo or video of the library: a copy in a folder of its own, since iOS takes its file back at once.
private nonisolated struct PickedPhoto: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try Self($0) }
        FileRepresentation(importedContentType: .image) { try Self($0) }
    }

    private init(_ received: ReceivedTransferredFile) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "picked-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: file)
    }
}

// MARK: - In the box

/// What goes along, above the words.
struct FileTiles: View {
    let box: MessageBox
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    private struct One: Identifiable {
        let id: UUID
        var file: PhoneFile?
    }

    var body: some View {
        // (The same place from the press in the picker on, with its picture once that is there.)
        let all = app.files(in: box).map { One(id: $0.id, file: $0) } + (app.coming[box] ?? []).map { One(id: $0) }
        // On a phone on its side there is no more room above the keyboard.
        let isSmall = height == .compact && isOverKeyboard
        if !all.isEmpty {
            ScrollViewReader { row in ScrollView(.horizontal) {
                HStack(spacing: isSmall ? 7 : 11) {
                    ForEach(all) { one in
                        FileTile(file: one.file, copies: app.shown.files, isSmall: isSmall) { app.takeOut(one.id, of: box) }
                            .transition(isCalm ? .opacity : .scale(scale: 0.7).combined(with: .offset(y: 16)).combined(with: .opacity))
                    }
                }
                .padding(.top, isSmall ? 6 : 13)
                .padding(.bottom, isSmall ? 0 : 2)
            }
            .contentMargins(.horizontal, 14, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            // To what was just picked, once it has its place: the box grows until then, and it went only part of the way.
            .onChange(of: all.map(\.id)) { old, new in
                guard let last = new.last, !old.contains(last) else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { row.scrollTo(last, anchor: .trailing) }
                }
            } }
            // (The box is low again before they would have faded: they lay over what is written there.)
            .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.07))))
        }
    }
}

private struct FileTile: View {
    /// Nil: it is still coming.
    let file: PhoneFile?
    let copies: PhoneFiles
    /// Only what it is: it is taken out once the keyboard is gone.
    let isSmall: Bool
    let takeOut: () -> Void
    @State private var preview: URL?

    var body: some View {
        let side: CGFloat = isSmall ? 28 : 60, shape = RoundedRectangle(cornerRadius: isSmall ? 8 : 13, style: .continuous)
        Button {
            Keyboard.putAway()
            preview = file.map(copies.url)
        } label: {
            ZStack {
                Color.codeBack
                if let file { FilePicture(file: file, copies: copies) { name(file) }.transition(.opacity) } else { LoopMark(side: 20).transition(.opacity) }
            }
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.ink, lineWidth: 2) }
            .contentShape(shape)
        }
        .buttonStyle(.press)
        .disabled(file == nil)
        .holds {
            guard let file, AgentMediaType(fileName: file.name)?.kind == .picture else { return [] }
            let url = copies.url(of: file)
            return [HoldAct(name: "Copy Image", icon: .copy, works: {
                await ImageCopy.copy(from: url)
            }) {}]
        }
        .accessibilityLabel(file?.name ?? "Loading")
        .accessibilityHint("Shows it")
        .overlay(alignment: .topTrailing) {
            if !isSmall { Button(action: takeOut) {
                PenMark(.close, side: 9, weight: 3.6).foregroundStyle(Color.card).frame(width: 20, height: 20).background(Color.ink, in: .circle).frame(width: 38, height: 38).contentShape(.rect)
            }
            .buttonStyle(.press)
            .offset(x: 14, y: -14)
            .accessibilityLabel("Remove \(file?.name ?? "it")")
            .transition(.opacity) }
        }
        .dynamicTypeSize(.large)
        .quickLookPreview($preview)
    }

    private func name(_ file: PhoneFile) -> some View {
        VStack(spacing: 2) {
            PenMark(.file, side: isSmall ? 16 : 20)
            if !isSmall { Text(verbatim: file.name).font(.system(size: 10, weight: .bold, design: .rounded)).lineLimit(1).truncationMode(.middle) }
        }
        .padding(.horizontal, isSmall ? 0 : 4)
    }
}

/// The small picture of one of these, or what is there without.
private struct FilePicture<Without: View>: View {
    let file: PhoneFile
    let copies: PhoneFiles
    @ViewBuilder var without: Without
    @State private var image: UIImage?
    @State private var isLooked = false

    var body: some View {
        ZStack {
            if let image {
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.transition(.opacity)
                if AgentMediaType(fileName: file.name)?.kind == .video { PenMark(.play, side: 14, weight: 2.6).foregroundStyle(.white).frame(width: 30, height: 30).background(.black.opacity(0.55), in: .circle) }
            } else if isLooked { without.transition(.opacity) }
        }
        .animation(.fade, value: isLooked)
        .task(id: file.id) {
            image = await UIImage(contentsOfFile: copies.smallURL(of: file).path)?.byPreparingForDisplay()
            isLooked = true
        }
    }
}

// MARK: - On its way

/// The pictures of a message that isn't there yet, where the chat will have them.
struct SentPictures: View {
    let files: [PhoneFile]
    let copies: PhoneFiles
    @State private var preview: URL?
    @ScaledMetric(relativeTo: .subheadline) private var line = 46.0
    @Environment(\.dynamicTypeSize) private var textSize

    /// Those that the chat shows. All others are in a line below the words.
    static func areShown(_ file: PhoneFile) -> Bool { AgentMediaType(fileName: file.name) != nil }

    var body: some View {
        MediaRows(shapes: files.map(shape(of:)), lineHeight: textSize.isAccessibilitySize ? line * 1.5 : line, isTrailing: true) {
            ForEach(files) { file in
                Button {
                    Keyboard.putAway()
                    let url = copies.url(of: file)
                    if FileManager.default.fileExists(atPath: url.path) { preview = url }
                } label: {
                    ZStack {
                        Color.codeBack
                        FilePicture(file: file, copies: copies) {
                            HStack(spacing: 11) {
                                PenMark(AgentMediaType(fileName: file.name)?.kind == .audio ? .speaker : .picture, side: 19)
                                Text(verbatim: file.name).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                    .contentShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.pressRow)
                .holds {
                    guard AgentMediaType(fileName: file.name)?.kind == .picture else { return [] }
                    let url = copies.url(of: file)
                    return [HoldAct(name: "Copy Image", icon: .copy, works: {
                        await ImageCopy.copy(from: url)
                    }) {}]
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(file.name)
                .accessibilityHint("Opens it")
                .accessibilityAddTraits(AgentMediaType(fileName: file.name)?.kind == .picture ? [.isImage, .isButton] : .isButton)
            }
        }
        .frame(maxWidth: .infinity)
        .quickLookPreview($preview)
    }

    /// As `PhoneMediaItem.shape`.
    private func shape(of file: PhoneFile) -> PhoneMediaRows.Shape {
        switch AgentMediaType(fileName: file.name)?.kind {
        case .audio?, nil: .line
        case .video?: .picture(file.size ?? CGSize(width: 480, height: 270))
        case .picture?: .picture(file.size ?? CGSize(width: 240, height: 180))
        }
    }
}
