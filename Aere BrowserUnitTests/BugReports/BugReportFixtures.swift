@testable import Aere_Browser
import Foundation

/// Crash reports shaped like the .ips files macOS 26-27 writes (two JSON documents: a header line, then the report),
/// trimmed to the keys Aere reads plus a few it must leave out.
enum BugReportFixtures {
    static let bundleID = "com.sanskarthapa.Aere-Browser"

    static func header(bugType: String = "309", bundleID: String = bundleID, name: String = "Aere Browser",
                       incident: String = "8F1C2A3B-0000-4000-8000-00000000AAAA") -> String {
        #"{"app_name":"\#(name)","timestamp":"2026-12-18 10:41:08.00 -0800","app_version":"1.0.0","slice_uuid":"5b1e3d0c-1111-3333-9999-abcdefabcdef","build_version":"991","platform":1,"bundleID":"\#(bundleID)","share_with_app_devs":0,"is_first_party":0,"bug_type":"\#(bugType)","os_version":"macOS 27.2 (27C55)","roots_installed":0,"name":"\#(name)","incident_id":"\#(incident)"}"#
    }

    /// A Swift fatal error on the main thread, symbolicated (a Dev build).
    static let swiftCrashBody = #"""
    {
      "uptime" : 5120,
      "procRole" : "Foreground",
      "userID" : 501,
      "modelCode" : "Mac14,3",
      "captureTime" : "2026-12-18 10:41:07.5421 -0800",
      "incident" : "8F1C2A3B-0000-4000-8000-00000000AAAA",
      "pid" : 4242,
      "procName" : "Aere Browser",
      "procPath" : "\/Users\/jane\/Applications\/Aere Browser.app\/Contents\/MacOS\/Aere Browser",
      "bundleInfo" : {"CFBundleShortVersionString":"1.0.0","CFBundleVersion":"991","CFBundleIdentifier":"com.sanskarthapa.Aere-Browser"},
      "crashReporterKey" : "C0FFEE00-1234-5678-9ABC-DEF012345678",
      "sleepWakeUUID" : "11111111-2222-3333-4444-555555555555",
      "exception" : {"codes":"0x0000000000000001, 0x00000001a2b3c4d5","rawCodes":[1,7021001941],"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
      "termination" : {"flags":0,"code":5,"namespace":"SIGNAL","indicator":"Trace\/BPT trap: 5","byProc":"exc handler","byPid":4242},
      "asi" : {"libswiftCore.dylib":["Aere_Browser\/BrowserWindowController.swift:1260: Fatal error: Unexpectedly found nil while unwrapping an Optional value"]},
      "faultingThread" : 0,
      "threads" : [
        {"triggered":true,"id":9001,"queue":"com.apple.main-thread","threadState":{"x":[{"value":1}]},"frames":[
          {"imageOffset":40000,"symbol":"_assertionFailure(_:_:file:line:flags:)","symbolLocation":172,"imageIndex":1},
          {"imageOffset":1234567,"symbol":"BrowserWindowController.performSwitch(to:)","symbolLocation":120,"imageIndex":0},
          {"imageOffset":1234999,"symbol":"BrowserWindowController.switchToSpace(_:animated:)","symbolLocation":88,"imageIndex":0},
          {"imageOffset":555,"symbol":"-[NSApplication run]","symbolLocation":480,"imageIndex":2}
        ]},
        {"id":9002,"name":"com.apple.NSEventThread","frames":[{"imageOffset":1,"imageIndex":2}]}
      ],
      "usedImages" : [
        {"source":"P","arch":"arm64","base":4294967296,"size":9000000,"uuid":"5b1e3d0c-1111-3333-9999-abcdefabcdef","path":"\/Users\/jane\/Applications\/Aere Browser.app\/Contents\/MacOS\/Aere Browser","name":"Aere Browser"},
        {"source":"P","arch":"arm64e","base":1,"size":1,"uuid":"aaaaaaaa-1111-3333-9999-abcdefabcdef","path":"\/usr\/lib\/swift\/libswiftCore.dylib","name":"libswiftCore.dylib"},
        {"source":"P","arch":"arm64e","base":2,"size":1,"uuid":"bbbbbbbb-1111-3333-9999-abcdefabcdef","path":"\/System\/Library\/Frameworks\/AppKit.framework\/Versions\/C\/AppKit","name":"AppKit"}
      ]
    }
    """#

    /// An uncaught Objective-C exception in a stripped Release build: frames have offsets only.
    static let exceptionCrashBody = #"""
    {
      "captureTime" : "2026-12-18 11:00:00.00 -0800",
      "procName" : "Aere Browser",
      "bundleInfo" : {"CFBundleShortVersionString":"1.0.0","CFBundleVersion":"991","CFBundleIdentifier":"com.sanskarthapa.Aere-Browser"},
      "exception" : {"type":"EXC_CRASH","signal":"SIGABRT"},
      "asi" : {"CoreFoundation":["*** Terminating app due to uncaught exception 'NSRangeException', reason: '*** -[__NSArrayM objectAtIndex:]: index 5 beyond bounds [0 .. 2] for jane@example.com at https:\/\/bank.example\/a?t=1'"]},
      "threads" : [
        {"triggered":true,"queue":"com.apple.main-thread","frames":[{"imageOffset":100,"symbol":"__pthread_kill","symbolLocation":8,"imageIndex":1},{"imageOffset":200,"symbol":"abort","symbolLocation":124,"imageIndex":1}]}
      ],
      "lastExceptionBacktrace" : [
        {"imageOffset":300,"symbol":"__exceptionPreprocess","symbolLocation":176,"imageIndex":2},
        {"imageOffset":1715004,"imageIndex":0},
        {"imageOffset":1715900,"imageIndex":0}
      ],
      "usedImages" : [
        {"path":"\/Applications\/Aere Browser.app\/Contents\/MacOS\/Aere Browser","name":"Aere Browser"},
        {"name":"libsystem_kernel.dylib"},
        {"name":"CoreFoundation"}
      ]
    }
    """#

    static func ips(header: String = header(), body: String = swiftCrashBody) -> Data {
        Data((header + "\n" + body).utf8)
    }

    static let system = BugReport.System(macOS: "27.2 (27C55)", model: "Mac14,3", arch: "arm64", memoryGB: 16, cpuCores: 8,
                                         displays: 1, lowPower: false, thermal: "nominal")
    static let app = BugReport.App(version: "1.0.0", build: "995", flavor: "release")
    static let state: [String: BugReport.Value] = ["tabs": .number(12), "reduceMotion": .flag(false), "tabSleep": .word("normally")]
    static let scrubber = BugReportScrubber(ownNames: ["jane", "Jane Appleseed"])
}
