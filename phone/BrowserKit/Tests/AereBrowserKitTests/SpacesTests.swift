import Foundation
import Testing
@testable import AereBrowserKit

@MainActor struct SpacesTests {
    private func url(_ text: String) -> URL { URL(string: "https://\(text).example/")! }

    /// A pinned tab "p", "q" in a folder "F", and "a", "b", "c" in Today.
    private func filled() -> (sidebar: PhoneSidebar, ids: [String: UUID]) {
        var sidebar = PhoneSidebar(), ids: [String: UUID] = [:]
        for name in ["c", "b", "a", "q", "p"] { ids[name] = sidebar.open(url(name), title: name) }
        sidebar.pin(ids["p"]!)
        ids["F"] = sidebar.makeFolder("F", in: sidebar.current)
        sidebar.pin(ids["q"]!, folder: ids["F"])
        return (sidebar, ids)
    }
    private func pinned(_ sidebar: PhoneSidebar, _ folder: UUID? = nil) -> String { sidebar.pinned(in: sidebar.current, folder: folder).map(\.shownTitle).joined() }
    private func today(_ sidebar: PhoneSidebar) -> String { sidebar.today(in: sidebar.current, folder: nil).map(\.shownTitle).joined() }

    @Test func aNewSpaceIsReadyAtOnce() {
        var sidebar = PhoneSidebar()
        let home = sidebar.current, id = sidebar.makeSpace(), other = sidebar.makeSpace()
        #expect(sidebar.spaces.map(\.name) == ["Home", "Space", "Space 2"] && sidebar.current == other)
        #expect(sidebar.space(id)?.profile == sidebar.space(home)?.profile)
        #expect(Set(sidebar.spaces.compactMap(\.paint)).count == 2, "each in a color of its own")
        sidebar.renameSpace(id, to: " Trip\n")
        sidebar.renameSpace(other, to: "trip")
        #expect(sidebar.space(id)?.name == "Trip" && sidebar.space.name == "trip 2")
        sidebar.renameSpace(other, to: "trip 2")
        #expect(sidebar.space.name == "trip 2", "its own name isn't taken")
        sidebar.paintSpace(id, .sea)
        sidebar.setIcon("leaf", ofSpace: id)
        #expect(sidebar.space(id)?.paint == .sea && sidebar.space(id)?.look.icon == .symbol("leaf"))
        sidebar.setIcon(nil, ofSpace: id)
        #expect(sidebar.space(id)?.look.icon == nil)
    }

    @Test func allThatIsOfferedCanBeDrawn() {
        #expect(PhoneSpace.icons.count == 47)
        #expect(PhoneSpace.iconPageCount == 3)
        #expect(PhoneSpace.iconPages.allSatisfy { $0.count == 16 })
        #expect(PhoneSpace.iconPages[0][0] == PhoneSpace.iconDotToken)
        for icon in PhoneSpace.icons {
            #expect(PhoneLook(theme: "paper", color: nil, icon: "sf:\(icon)").icon == .symbol(icon))
            #expect(PhoneSpace.iconPath(icon) != nil)
        }
        #expect(Set(PhoneSpaceColor.allCases.map(\.encoded)).count == PhoneSpaceColor.allCases.count)
    }

    @Test func everyIconHasAName() {
        for icon in [PhoneSpace.iconDotToken] + PhoneSpace.icons {
            #expect(!PhoneSpace.iconName(icon).isEmpty)
        }
        // Legacy SF Symbol aliases remain valid and map cleanly to canonical ink icons.
        #expect(PhoneSpace.canonicalIconID("hammer") == "wrench")
        #expect(PhoneSpace.canonicalIconID("gamecontroller") == "gamepad")
        #expect(PhoneSpace.canonicalIconID("music.note") == "music")
        #expect(PhoneSpace.canonicalIconID("cart") == "bag")
        #expect(PhoneSpace.canonicalIconID("graduationcap") == "gradcap")
        #expect(PhoneSpace.iconName("music.note") == "Music")
    }

    @Test func unifiedEditorHelpersCoverColorIconAndInlineProfile() {
        var sidebar = PhoneSidebar()
        let spaceID = sidebar.current

        // Scribble colour spec: presets, hex, harmony stops, intensity/grain, clear.
        let preset = PhoneSpaceColorSpec.presetPages[0][7].spec
        sidebar.setColorSpec(preset, ofSpace: spaceID)
        #expect(sidebar.space(spaceID)?.look.colorSpec == preset)

        let added = preset.addingStop()
        #expect(added.stops.count == 2)
        let tripled = added.addingStop()
        #expect(tripled.stops.count == 3)
        let cycled = tripled.cyclingHarmony()
        #expect(cycled.harmony != tripled.harmony)
        let hexed = preset.applying(hex: "#3A7BD5")
        #expect(hexed != nil)
        #expect(preset.applying(hex: "not-hex") == nil)

        sidebar.setColorSpec(nil, ofSpace: spaceID)
        #expect(sidebar.space(spaceID)?.look.isPlain == true)

        // Icons: canonical ink, legacy alias, emoji, invalid refused, clear.
        let r1 = sidebar.setRawIcon("paintbrush", ofSpace: spaceID)
        #expect(r1)
        #expect(sidebar.space(spaceID)?.look.icon == .symbol("paintbrush"))
        let r2 = sidebar.setRawIcon("sf:music.note", ofSpace: spaceID)
        #expect(r2)
        #expect(sidebar.space(spaceID)?.look.icon == .symbol("music.note"))
        #expect(sidebar.space(spaceID)?.look.inkPath == PhoneSpace.iconPath("music"))
        let r3 = sidebar.setRawIcon("🌱", ofSpace: spaceID)
        #expect(r3)
        #expect(sidebar.space(spaceID)?.look.icon == .emoji("🌱"))
        let r4 = sidebar.setRawIcon("bad icon", ofSpace: spaceID)
        #expect(!r4)
        #expect(sidebar.space(spaceID)?.look.icon == .emoji("🌱"))
        let r5 = sidebar.setRawIcon(nil, ofSpace: spaceID)
        #expect(r5)
        #expect(sidebar.space(spaceID)?.look.icon == nil)

        // Inline profile creation: rejects empty/duplicate, adds & assigns valid profile.
        let blankProfile = sidebar.makeProfile(named: "   ", assigningToSpace: spaceID)
        #expect(blankProfile == nil)
        let existing = sidebar.keptProfiles[0].name
        let dupProfile = sidebar.makeProfile(named: existing.lowercased(), assigningToSpace: spaceID)
        #expect(dupProfile == nil)
        let studioID = sidebar.makeProfile(named: "Studio", assigningToSpace: spaceID)
        #expect(studioID != nil)
        #expect(sidebar.space(spaceID)?.profile == studioID)
        #expect(sidebar.profile(studioID!)?.name == "Studio")
    }

    @Test func draftPreventsCancelOverwriteAndPreservesEmptyPadSettings() {
        var sidebar = PhoneSidebar()
        let spaceID = sidebar.current
        let originalProfile = sidebar.space(spaceID)!.profile
        let otherProfile = sidebar.makeProfile(named: "Work")!

        // 1. Open draft on an existing Space; another Mac renames & recolours it before Cancel.
        var draft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        draft.selectProfile(otherProfile)
        let stagedProfileID = draft.stageNewProfile(named: "Temp", existingNames: sidebar.keptProfiles.map(\.name))
        #expect(stagedProfileID != nil)
        #expect(sidebar.space(spaceID)?.profile == originalProfile, "Draft profile edit does not mutate sidebar before Save")
        #expect(sidebar.profile(stagedProfileID!) == nil, "Staged profile does not pollute sidebar before Save")

        // Concurrent synced update from another device.
        sidebar.renameSpace(spaceID, to: "Mac Renamed")
        let macColor = PhoneSpaceColorSpec.presetPages[0][5].spec
        sidebar.setColorSpec(macColor, ofSpace: spaceID)

        // Discarding the draft leaves the Mac's concurrent changes and profiles untouched.
        #expect(sidebar.space(spaceID)?.name == "Mac Renamed")
        #expect(sidebar.space(spaceID)?.look.colorSpec == macColor)
        #expect(sidebar.space(spaceID)?.profile == originalProfile)
        #expect(!sidebar.keptProfiles.contains { $0.name == "Temp" })

        // 2. Partial edit: edit only colour (including Dark/Intensity/Grain on empty pad), leave name untouched.
        var emptyDraft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        emptyDraft.colorSpec = PhoneSpaceColorSpec(stops: [], intensity: 0.8, grain: 0.5, mode: .dark)
        emptyDraft.setColorSpec(emptyDraft.colorSpec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: 0.55, saturation: 0.6)))
        #expect(emptyDraft.colorSpec.mode == .dark, "Mode survives placing first dot")
        #expect(emptyDraft.colorSpec.intensity == 0.8, "Intensity survives placing first dot")
        #expect(emptyDraft.colorSpec.grain == 0.5, "Grain survives placing first dot")
        #expect(!emptyDraft.nameEdited)
        sidebar.applySpaceDraft(emptyDraft)
        #expect(sidebar.space(spaceID)?.name == "Mac Renamed", "Untouched name survives Save")
        #expect(sidebar.space(spaceID)?.look.colorSpec?.mode == .dark)

        // 3. Inline profile staged in draft is created & assigned on Save.
        var profileDraft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        let pendingID = profileDraft.stageNewProfile(named: "Research", existingNames: sidebar.keptProfiles.map(\.name))
        #expect(pendingID != nil)
        #expect(!sidebar.keptProfiles.contains { $0.name == "Research" })
        let researchCommit = sidebar.applySpaceDraftCheckingConflicts(profileDraft)
        #expect(researchCommit == .applied)
        let created = sidebar.keptProfiles.first { $0.name == "Research" }
        #expect(created != nil)
        #expect(sidebar.space(spaceID)?.profile == created?.id)

        // 4. Name-only Save on a Space opened with an emoji preserves a concurrent icon change.
        let setSeed = sidebar.setRawIcon("🌱", ofSpace: spaceID)
        #expect(setSeed)
        var emojiNameDraft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        emojiNameDraft.setName("Garden")
        #expect(!emojiNameDraft.iconEdited)
        // Concurrent Mac icon change while editor is open.
        let setRocket = sidebar.setRawIcon("rocket", ofSpace: spaceID)
        #expect(setRocket)
        let emojiCommit = sidebar.applySpaceDraftCheckingConflicts(emojiNameDraft)
        #expect(emojiCommit == .applied)
        #expect(sidebar.space(spaceID)?.name == "Garden")
        #expect(sidebar.space(spaceID)?.look.icon == .symbol("rocket"), "Concurrent icon change preserved")

        // 5. Staged profile name collision refuses commit with zero mutations (never silently picks another profile).
        var collisionDraft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        collisionDraft.setName("Should Not Apply")
        let collidingPendingID = collisionDraft.stageNewProfile(named: "Colliding", existingNames: sidebar.keptProfiles.map(\.name))
        #expect(collidingPendingID != nil)
        // Another device creates "colliding" before Save.
        let otherDeviceProfileID = sidebar.makeProfile(named: "colliding")!
        let beforeProfile = sidebar.space(spaceID)?.profile
        let beforeName = sidebar.space(spaceID)?.name
        let collisionCommit = sidebar.applySpaceDraftCheckingConflicts(collisionDraft)
        #expect(collisionCommit == .duplicateProfileName("Colliding"))
        #expect(sidebar.space(spaceID)?.profile == beforeProfile)
        #expect(sidebar.space(spaceID)?.profile != otherDeviceProfileID)
        #expect(sidebar.space(spaceID)?.name == beforeName)
    }

    @Test func editThenRestoreEmojiClearsDirtyFlagAndPreservesConcurrentIcon() {
        var sidebar = PhoneSidebar()
        let spaceID = sidebar.current

        // Open with emoji 🌱, edit to intermediate 🚀, then restore 🌱.
        let setSeed = sidebar.setRawIcon("🌱", ofSpace: spaceID)
        #expect(setSeed)
        var draft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        draft.setIcon("🚀")
        #expect(draft.icon == "🚀" && draft.iconEdited)
        draft.restoreInitialIcon()
        #expect(draft.icon == "🌱" && !draft.iconEdited)

        // Also verify clear -> restore path leaves iconEdited false (never saves cleared icon).
        draft.setIcon(nil)
        #expect(draft.icon == nil && draft.iconEdited)
        draft.restoreInitialIcon()
        #expect(draft.icon == "🌱" && !draft.iconEdited)

        // Concurrent Mac icon change while editor is open survives Save after revert.
        draft.setName("Reverted Emoji")
        let setStar = sidebar.setRawIcon("star", ofSpace: spaceID)
        #expect(setStar)
        let commit = sidebar.applySpaceDraftCheckingConflicts(draft)
        #expect(commit == .applied)
        #expect(sidebar.space(spaceID)?.name == "Reverted Emoji")
        #expect(sidebar.space(spaceID)?.look.icon == .symbol("star"))

        // Opening with a symbol, typing an emoji, then clearing restores the opening symbol cleanly.
        var symbolDraft = PhoneSpaceEditorDraft(space: sidebar.space(spaceID)!, isNew: false)
        symbolDraft.setIcon("🔥")
        #expect(symbolDraft.icon == "🔥" && symbolDraft.iconEdited)
        symbolDraft.restoreInitialIcon()
        #expect(symbolDraft.icon == "sf:star" && !symbolDraft.iconEdited)
    }

    @Test func aDeletedSpaceLeavesWhatIsOpen() {
        var sidebar = PhoneSidebar()
        let home = sidebar.current, id = sidebar.makeSpace(), open = sidebar.open(url("open"))
        sidebar.deleteSpace(id)
        #expect(sidebar.current == home && sidebar[open]?.space == home)
        sidebar.openPrivate()
        sidebar.open(url("secret"))
        sidebar.deleteSpace(home)
        #expect(sidebar.space(home) != nil, "a private one doesn't count")
        sidebar.deleteSpace(sidebar.current)
        #expect(sidebar.isPrivate)
        let new = sidebar.makeSpace()
        #expect(sidebar.spaces.map(\.id).firstIndex(of: new) == 1 && sidebar.keptSpaces.count == 2, "private tabs stay last")
        #expect(sidebar.space.profile == sidebar.space(home)?.profile)
    }

    @Test func theMacsSeeIt() async {
        let cloud = cloudWithAMac(), one = Device(cloud, "One"), two = Device(cloud, "Two")
        await one.join()
        await two.join()
        let id = one.browser.change { sidebar in
            let id = sidebar.makeSpace()
            sidebar.renameSpace(id, to: "Trip")
            sidebar.paintSpace(id, .rose)
            sidebar.deleteSpace(sidebar.spaces.first { $0.name == "Work" }!.id)
            return id
        }
        await one.sync()
        await two.sync()
        #expect(two.spaces == ["Everyday", "Trip"] && two.browser.sidebar.space(id)?.paint == .rose)
        let pinned = one.browser.sidebar.pinned(in: one.space("Everyday").id)
        one.browser.change { $0.go(to: one.space("Everyday").id); $0.drop(pinned[1].id, .before(pinned[0].id)) }
        await one.sync()
        await two.sync()
        #expect(two.pinned("Everyday") == ["News", "Mail", "Trip"])
    }

    @Test func tabsGoWhereTheyAreDropped() {
        var (sidebar, ids) = filled()
        #expect(pinned(sidebar) == "pF" && today(sidebar) == "abc")
        let did1 = sidebar.drop(ids["c"]!, .before(ids["a"]!))
        #expect(did1)
        #expect(today(sidebar) == "cab")
        sidebar.drop(ids["c"]!, .after(ids["a"]!))
        #expect(today(sidebar) == "acb")
        sidebar.drop(ids["p"]!, .after(ids["F"]!))
        #expect(pinned(sidebar) == "Fp")
        sidebar.drop(ids["p"]!, .into(ids["F"]!))
        #expect(pinned(sidebar) == "F" && pinned(sidebar, ids["F"]) == "qp")
        sidebar.drop(ids["p"]!, .before(ids["q"]!))
        #expect(pinned(sidebar, ids["F"]) == "pq")
        sidebar.drop(ids["q"]!, .before(ids["F"]!))
        #expect(pinned(sidebar) == "qF" && pinned(sidebar, ids["F"]) == "p")
    }

    @Test func overTodaysHeadingATabIsPinnedOrNot() {
        var (sidebar, ids) = filled()
        sidebar.drop(ids["b"]!, .lastPinned)
        #expect(pinned(sidebar) == "pFb" && today(sidebar) == "ac")
        sidebar.drop(ids["a"]!, .before(ids["q"]!))
        #expect(pinned(sidebar, ids["F"]) == "aq" && today(sidebar) == "c")
        sidebar.drop(ids["p"]!, .firstOfToday)
        #expect(today(sidebar) == "pc" && sidebar[ids["p"]!]?.page == nil)
        sidebar.drop(ids["b"]!, .after(ids["c"]!))
        #expect(today(sidebar) == "pcb" && pinned(sidebar) == "F")
        #expect(sidebar.items.count == 6 && sidebar.isSound)
    }

    @Test func whatCannotBeThereStaysWhereItIs() {
        var (sidebar, ids) = filled()
        let inner = sidebar.makeFolder("I", in: sidebar.current)!
        let did2 = sidebar.drop(inner, .into(ids["F"]!))
        #expect(did2, "a folder in a folder, as on the Mac")
        let was = sidebar
        let did3 = sidebar.drop(ids["F"]!, .into(inner))
        #expect(!did3, "not into itself")
        let did4 = sidebar.drop(ids["F"]!, .into(ids["F"]!))
        #expect(!did4)
        let did5 = sidebar.drop(ids["F"]!, .firstOfToday)
        #expect(!did5, "folders keep their part")
        let did6 = sidebar.drop(ids["a"]!, .before(ids["a"]!))
        #expect(!did6)
        let did8 = sidebar.drop(ids["a"]!, .before(UUID()))
        #expect(!did8)
        var other = sidebar
        let empty = other.open(nil), isPinned = other.drop(empty, .lastPinned)
        #expect(!isPinned, "nothing to pin")
        #expect(sidebar == was)
        sidebar.openPrivate()
        let secret = sidebar.open(url("secret"))
        let did7 = sidebar.drop(secret, .lastPinned)
        #expect(!did7 && sidebar[secret]?.section == .today)
    }

    @Test func theLastTabTakesItsFolderInTodayAlong() {
        var (sidebar, ids) = filled()
        let folder = sidebar.moveToNewFolder(ids["b"]!)!
        sidebar.drop(ids["b"]!, .before(ids["a"]!))
        #expect(sidebar[folder] == nil && today(sidebar) == "bac")
    }

    @Test func aFingerFindsThePlace() {
        var (sidebar, ids) = filled()
        // p 40-80, F 80-120, (q 120-160,) Today's heading 160-200, a, b, c from 200 on.
        sidebar.expand(ids["F"]!, true)
        var frames: [UUID: ClosedRange<Double>] = [:]
        for (index, name) in ["p", "F", "q"].enumerated() { frames[ids[name]!] = Double(40 + index * 40)...Double(80 + index * 40) }
        for (index, name) in ["a", "b", "c"].enumerated() { frames[ids[name]!] = Double(200 + index * 40)...Double(240 + index * 40) }
        func place(_ name: String, _ y: Double) -> PhoneSidebar.Drop? { sidebar.dropPlace(of: ids[name]!, at: y, in: sidebar.current, frames: frames, heading: 160...200)?.drop }
        #expect(place("a", 10) == .before(ids["p"]!), "above everything")
        #expect(place("a", 70) == .after(ids["p"]!))
        #expect(place("a", 85) == .before(ids["F"]!))
        #expect(place("a", 100) == .into(ids["F"]!))
        #expect(place("a", 118) == .before(ids["q"]!), "first in the open folder")
        #expect(place("a", 170) == .lastPinned && place("p", 190) == .before(ids["a"]!))
        #expect(place("a", 230) == nil, "it is there already")
        #expect(place("a", 270) == .after(ids["b"]!))
        #expect(place("a", 900) == .after(ids["c"]!), "below everything")
        #expect(place("F", 210) == nil && place("F", 45) == .before(ids["p"]!), "a folder keeps its part")
        #expect(place("q", 100) == nil, "in there already, and the last one")
        let box = sidebar.dropPlace(of: ids["a"]!, at: 100, in: sidebar.current, frames: frames, heading: 160...200)
        #expect(box?.folder == ids["F"])
    }

    @Test func withoutTodayThePlaceBelowIsToday() {
        var sidebar = PhoneSidebar()
        let id = sidebar.open(url("p"))
        sidebar.pin(id)
        func place(_ y: Double) -> PhoneSidebar.DropPlace? { sidebar.dropPlace(of: id, at: y, in: sidebar.current, frames: [id: 40...80], heading: nil) }
        #expect(place(60) == nil && place(84) == nil && place(100)?.drop == .firstOfToday)
    }

    @Test func oneStepWithoutDragging() {
        var (sidebar, ids) = filled()
        #expect(!sidebar.canNudge(ids["a"]!, by: -1) && sidebar.canNudge(ids["a"]!, by: 1) && !sidebar.canNudge(ids["q"]!, by: 1))
        sidebar.nudge(ids["a"]!, by: 1)
        #expect(today(sidebar) == "bac")
        sidebar.nudge(ids["c"]!, by: -1)
        #expect(today(sidebar) == "bca")
    }

    @Test func aTabIsNeverLetGoInAnotherSpace() {
        var (sidebar, ids) = filled()
        let new = sidebar.makeSpace()
        #expect(sidebar.dropPlace(of: ids["p"]!, at: 300, in: new, frames: [:], heading: nil) == nil)
        #expect(sidebar.dropPlace(of: ids["a"]!, at: -10, in: new, frames: [:], heading: 0...40) == nil)
    }

    @Test func theOnlyTabOfAFolderIsThereAlready() {
        var (sidebar, ids) = filled()
        let folder = sidebar.moveToNewFolder(ids["b"]!)!
        sidebar.expand(folder, true)
        #expect(sidebar.dropPlace(of: ids["b"]!, at: 20, in: sidebar.current, frames: [folder: 0...40, ids["b"]!: 40...80], heading: -40...0) == nil)
    }

    @Test func theLastSpaceOfAProfileIsKnown() async {
        let one = Device(cloudWithAMac(), "One")
        await one.join()
        var sidebar = one.browser.sidebar
        let work = one.space("Work")
        #expect((sidebar.onlyProfile(of: work.id) != nil) == !sidebar.spaces.contains { $0.id != work.id && $0.profile == work.profile })
        sidebar.go(to: work.id)
        sidebar.makeSpace()
        #expect(sidebar.onlyProfile(of: work.id) == nil)
    }
}
