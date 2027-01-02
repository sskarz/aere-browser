//
//  AgentSkillVersions.swift
//  Aere Browser
//
//  (Managing things, part 5; review) Every text Aere ever wrote as one of its skills, as a SHA-256: Disconnect deletes a skill only
//  while it says exactly what Aere wrote. One that was edited since goes to the Trash instead, and the person is told.
//
//  When a skill's text changes, add its new hash here (`AgentDisconnectUnitTests.testEverySkillTextAereWritesIsKnown` fails with it
//  until then) and keep the old ones: copies from before are still in people's folders.
//

import Foundation

nonisolated enum AgentSkillVersions {
    /// By the skill's name. In the `aere` skill the path of its own command is "{path}".
    static let shipped: [String: Set<String>] = [
        "aere": [
            "0709fecdacf39673aeb4ef47cb27e84b9e74c61fb43bb5ff68c7cb08849a5cdc",
            "15db7e509e1dff8815aabc0872bdff4373f738f518f212029cd9910425f32162",
            "749544536555d6f7f2b973fa217f9c6934fc22121621e7bbb7fd045029226f37",  // Lean agent tools, step 3 (plain path)
            "79b14fb4005ced3f866f57a178114c68ca272fbbe568e64be64dad7812552b5e",  // Lean agent tools, step 3 (path with spaces)
            "9db4f4efaf28a1271359357da31434304e666f707e97d8ec2cd93a3cfb5dffbd",  // Names, hover, drag, append / replace (plain path)
            "48aac0adcfdd4f809a0d1803a402b5d831eccf77aa6f19553226bc56a2ca306a",  // The same (path with spaces)
            "d400407c8b72fa3131c3f8c235ffd17d602f2125dd790b08ab25b427780b4c40",  // rows, whole reads in scripts (plain path)
            "46473908eeabd7a8134a3776727f6968efa6b61e9cd77ebfaaae80ee5ecbfee6",  // The same (path with spaces)
            "858c030c1680a0552d61d080cde8228b1fa22faefcbfacf4f065868d3b866a08",  // Names outlast a reload, drag in a script (plain path)
            "3be9971280234e3a254d835fa93d63174159d471ab624f5cfaa41e7bb7cfc282",  // The same (path with spaces)
        ],
        "aere-projects": [
            "b3ae8134d7e18fdc93612165bf31f39f13f09fa5965946ec99346bb1e7f3c9eb",
            "a1edd6e66713592dbea5456f2cc95238b8088046534dd6f79ca853384f4b5fbf",
            "2cd810a5828cf4fbfc051e2ba11a3424d129b949eca140817e7215ca87f97909",
            "d660a794391e361e03a98ab79a4a5c46ff9ac70582de71ba378aa96e69e7130b",
            "0fb37c7f41fc729a855f3439a87969b19a21e598c11a87ce3910d94d421f7269",
            "aa32c8012ac75206d3eb49ee50e953f32db19892802239bb4c0f5a5eb74561a9",
            "583ffbaa1b4bee1d655390d42d74dbf18dfa3d1a98fdea630a72b526dc5c0fc7",
            "9a80bca5542d98ba9d889a8cbedc21622c533effd96029dd68bfc2e1b81b1bb3",
            "3c8365b41f9999235ed7da28f157008534dbb3eef189494c3b83f681efed2ce5",
            "70c190b99781f18f559292838997d79d9d48faa6cc3fbe9c3a99e7188e01de97",
            "0b19c7dba75ccf7c4fe2f904d0a8e69d152a9eda891eb32ff1c7fb1409215a9d",
            "4cf33777b67b3435385a97eb02a1e0d9407296ec12e0eb7b577ed5927ca216c7",
            "f8882c5cd57b3ceee088e2af66b12f4e43469b584f7d0ff57300be8e10f83d38",  // PR 170: the person's own message
            "22d19f68b8c1c70883ee85d74ad0a663518f1a86835ccaca45afcd0994378511",  // Project memory, part 1
            "535dc1c54ddb314dfcc249b0650701e37f29ec69452c77ce1dfa57caef302c2a",  // Project memory, part 1 review: rules
            "cda224c6763bb572652076a39f8824d515a872f8bfa8bc397f33a9f0a9833d3b",  // Project memory, part 3: background tidy
            "105610a4e9f9e63a75acdea14ca2b1231e2b611e0c7c80b35463063ffb54755a",  // Role on every harness: MANDATORY FIRST STEP
            "5a569d0fc1bf5efbcb4e556f8a1d1b16b3e07c5262cb7bfc64e508f9f97f5304",  // resolve_thread (the coordinator resolves threads)
            "2ebd5937c84446530291b535f8b7a514588803e6b7fe9961641b4c58cb74ddcc",  // SEC-G3: a memory rule is the quote itself
            "3a4497975b921394e9b8725933002f392e6c7af1c3f037f8d56696b12bfe244e",  // resolve_thread + SEC-G3
            "cb434120b2feeed32f6e681aec465a14efe4d6704097de957b23f58971d98c9b",  // Thread safety PR 1: own copy, shared folders, stash
            "a75b814e4b570738d4d2d4804d1a1f0cde9b45f289e6308e2b07349e9b026900",  // Coordinators write to other projects' coordinators
            "a36ac8cc6c69a842d4b67f3daf4999a4e48620e0632bc12b71fe822f39daf14a",  // Letting projects answer each other
            "68b111ba7c1686ca12c7b52384380a44a652206558efd93658644b5b15ac3773",  // Half as long; a few lookups are the coordinator's own
            "bb5bab1eacb1f0e44eca4f04da3ae2e26d8a07e5cb3a9f87f536312cbf62fb6b",  // Threads and other chats write to projects too
            "73b2ce36c6f30a1ff780017512f40412bcc7e30cafada73e0a8728c6c61f7a2c",  // No limit on how many threads
            "85bc3e98fb043b55b9997650b8fc6ca5e96b54a4daf2abb10c57cd8de49e6ae1",  // Says nothing of a limit, there is none
            "92216c79d6f2ee8b8f23782ce74feb3f94c66d95166af799d93781a3a2e76c54",  // PR 534: notify_person, list_threads(models: true)
            "2b2e688fa548dfbc892a47b04ef1c7667215735c49a948032f066c999a7f55d8",  // PR 534 + restored thread-safety wording
            "b4f0344e90a073235ee02acb0ff0046d87211b8dd698ec135e5ba609764fa329",  // PR 552: stuck-loop and flood fuse
            "1fbd1a10c8a7c2817a20a643122eefd333b1a59a4b9c32472a0449e51214d1d9",  // Remove update_status thread tool
            "7ed47156bc110551c77a1e9e49953d0c2d1bf8087c3c77e9b13d0bcb98e87114",  // a23 Option A: short plain 2-5 word thread titles
            "41413dde892aaf00417408d22f25660c1ad59b89a079c8d521d8434d7cebcdd4",  // notify_person sends directly (rate-limited; respects project mute)
        ],
        "aere-artifacts": [
            "2019799b6f84f69cdc51ccd4f207dcf46ad62050b971b97dbf12bf44bdb8146e",
            "e09c28c088ff28320a11bee573698214dcfa1fc6b2094d57175309acf609962c",
            "56d0cd3eecfe9a43d7c697e409b591f2c6c8b080ab2298f88a6baf4f576da8c2",  // Designs
            "a8af1558c892b6cbd2eb798db4d5b7e39a5cdd0962e13feb33ad1e2e367ce663",  // Slides
            "39eee49a415a75ec1044171bf48398d754a99d44682a841cf89d1bee71b281f7",  // A new one can be built on an earlier one, no house style
            "49740c0f1bd8f91b0ebf0018cd1dc5da39ce840692652512e9e625d866b30f52",  // The same, without how much of a file comes at once
            "8d160f456f647bf496ce976f4f7af3183863290785b3c7f73bdda2c62e94a6cb",  // PR 527: unified interactive canvas, design.json page tabs
            "7bb524b6929a9e76e886b24679a059ddd1e7a47cbb33e4350fabe57b83fe789f",  // PR 549: based_on layering, offset/limit paging, diagnostics
            "c633fae50615f90eda6a502660a2fa2f053a95c3cda495fb3c8503b0945afe29",  // Remove update_status thread tool
            "28c9a7e6910c7f51a30263d23d06f2fb88ea378513430915ce1255850db72593",  // resolve_comments on update_artifact and edit_artifact
        ],
        "aere-artifacts/designs.md": [
            "367ed9dd0365515467dca2a64f1766b689eee74f200f1df3f7cfc416ddd7b5cf",
            "529d177abe5e2fa95b1144ad495013f6750bae5d27a39586e92b01e92df3288e",  // Slides
            "29ee66ed5d225a0bcc6345592cdb0a1aa78eba20eda34c3a1bc6c8775dbb3293",  // No house style
            "7fe518c5b1fdfedc7004df0d89fb0090aaa5b5ed8b6b59c8ceed8aa8873f1006",  // PR 527: unified interactive canvas, design.json page tabs
            "aeae1cc73f65702e2a191fa5500caeddcee925b382d7d0984f89874209bd1799",  // PR 549: based_on layering, covers, diagnostics, offset/limit paging
        ],
        "aere-memory": [
            "643323f1c21ea60876d7209e5c2e1481c0491e4577eabc44a024fc61b14f176b",
        ],
        "aere-other-macs": [
            "decf9ad6ad07e3ae513f7764b59e43a8190f9023502234004c9306f086dae7e3",
        ],
    ]

    static func hash(_ text: String, skill: String) -> String {
        AgentConnectFiles.fingerprint(Data((skill == "aere" ? withoutPath(text) : text).utf8))
    }

    /// Whether `text` is one of the skill's texts as Aere wrote it.
    static func isShipped(_ text: String, skill: String) -> Bool { shipped[skill]?.contains(hash(text, skill: skill)) == true }

    /// Whether `text` is the `aere` command Aere puts beside its skill, with any key and any helper.
    static func isShippedCommand(_ text: String) -> Bool {
        guard let token = AgentConnectSkill.token(inWrapper: text), let run = text.range(of: "' exec '"),
              let end = text.range(of: "' \"$@\"", range: run.upperBound..<text.endIndex) else { return false }
        let helper = text[run.upperBound..<end.lowerBound].replacingOccurrences(of: "'\\''", with: "'")
        return text == AgentConnectSkill.wrapper(helperPath: helper, token: token)
    }

    /// "run `/Users/…/.agents/skills/aere/aere` (quote the path": the path is another one in every home folder.
    private static func withoutPath(_ text: String) -> String {
        guard let start = text.range(of: "command: run `"), let end = text.range(of: "`", range: start.upperBound..<text.endIndex) else { return text }
        let path = String(text[start.upperBound..<end.lowerBound])
        // (Lean agent tools) The path is also in the skill's `allowed-tools` line now: every copy of it reads "{path}".
        return path.hasSuffix("/aere") ? text.replacingOccurrences(of: path, with: "{path}") : text
    }
}
