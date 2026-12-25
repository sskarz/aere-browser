@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Perf, 2026-12-15) What the sidebar's project section costs to build (`ProjectSpaces.sectionModel`) and what a whole
/// sidebar refresh costs, with 20 projects of 20 unread reports each and a full Recent chats list. Every window builds
/// the section on every project change (a chat's phase, a permission question, a report, a rename), so this is paid
/// many times a minute while agents work. Uses only APIs main has too: the same test times main and a branch (read the
/// PERF-AGENTS lines).
extension AgentPaneE2ETests {
    func testPerfSidebarProjectSectionWithManyProjects() async throws {
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                AgentPaneRecentChats.clear()
            }
        }
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        let folder = try makePlainFolder("perf-site")
        paneMakeProject(controller, space.id, folder: folder)
        controller.setProjectSide(.agents)  // where the chats are listed
        addTeardownBlock { MainActor.assumeIsolated { controller.setProjectSide(.tabs) } }
        let projects = 20
        for index in 0..<projects {
            let project = AereProjects.create(name: "Perf project \(index)", icon: .stamp(.star, .ink), folders: [], coordinator: nil,
                                              profileID: space.profileID)
            addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, project.id) } }
            ProjectSpaces.restoreReports((0..<ProjectSpaces.maxReports).map { number in
                ProjectSpaces.Report(chatKey: UUID(), from: "t\(number) · Codex",
                                     text: "Report \(number): " + String(repeating: "the export works and its tests pass. ", count: 20),
                                     at: Date())
            }, in: project.id)
        }
        for index in 0..<AgentPaneRecentChats.maxKept {
            var chat = AgentPaneLastChat(kind: .codex, sessionID: "perf-\(index)", cwd: "/tmp/perf-\(index)", title: "Recent chat \(index)")
            chat.profileID = space.profileID
            AgentPaneRecentChats.record(chat)
        }
        controller.reloadSidebar()
        window.layoutIfNeeded()

        // The answers: (2026-12-16) reports ask nothing of the person, so no project counts them (each project's reports
        // are still gathered: that is what this measures).
        let model = try XCTUnwrap(ProjectSpaces.sectionModel(for: space, in: controller))
        let made = model.projects.filter { $0.name.hasPrefix("Perf project ") }
        XCTAssertEqual(made.count, projects)
        XCTAssertTrue(made.allSatisfy { $0.needsYou == 0 }, "unread reports aren't counted")
        XCTAssertTrue(made.allSatisfy { ProjectSpaces.inbox(in: $0.id).count == ProjectSpaces.maxReports }, "the inbox still lists them")
        XCTAssertEqual(model.waitingCount, 0)
        XCTAssertFalse(model.chats.isEmpty, "the recent chats are listed")
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.model?.waitingCount == model.waitingCount }

        func ms(_ body: () -> Void) -> Double {
            let start = ContinuousClock.now
            body()
            let took = start.duration(to: .now).components
            return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

        var modelMs: [Double] = []
        for _ in 0..<15 { modelMs.append(ms { for _ in 0..<20 { _ = ProjectSpaces.sectionModel(for: space, in: controller) } } / 20) }
        var reloadMs: [Double] = []
        for _ in 0..<15 {
            reloadMs.append(ms {
                controller.reloadSidebar()
                window.layoutIfNeeded()
            })
        }
        print("PERF-AGENTS sidebar project section, \(projects) projects × \(ProjectSpaces.maxReports) reports: sectionModel median "
              + "\(String(format: "%.3f", median(modelMs))) ms, whole reloadSidebar median \(String(format: "%.3f", median(reloadMs))) ms")
        XCTAssertLessThan(median(reloadMs), 1_000)
    }
}
