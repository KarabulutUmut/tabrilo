import AppKit
import ApplicationServices
import Foundation

guard CommandLine.arguments.count == 4, AXIsProcessTrusted() else {
    print("Native Accessibility access is required to press the isolated updater buttons."); exit(2)
}
let id = CommandLine.arguments[1], newBuild = CommandLine.arguments[2], expect = CommandLine.arguments[3]
guard id.hasPrefix("com.karabulutumut.tabrilo.rehearsal.") else { exit(2) }
if expect == "desktop" {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
          session["CGSSessionScreenIsLocked"] as? Bool != true else {
        print("Unlock the Mac desktop to exercise the native Sparkle consent windows.")
        exit(2)
    }
    exit(0)
}
if expect == "cleanup" {
    let matching = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    for app in matching { _ = app.terminate() }
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline && matching.contains(where: { !$0.isTerminated }) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    exit(matching.contains(where: { !$0.isTerminated }) ? 1 : 0)
}
func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success ? result : nil
}
func descendants(_ element: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    guard depth < 8 else { return [] }
    let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    return [element] + children.prefix(64).flatMap { descendants($0, depth + 1) }
}
var clicked = Set<String>()
var seenWindows = Set<String>()
let deadline = Date().addingTimeInterval(180)
var originalPID: pid_t?
while Date() < deadline {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    for app in apps {
        if originalPID == nil { originalPID = app.processIdentifier }
        if let path = app.bundleURL?.appendingPathComponent("Contents/Info.plist"),
           let plist = NSDictionary(contentsOf: path),
           plist["CFBundleVersion"] as? String == newBuild, app.processIdentifier != originalPID,
           expect == "accept", clicked.count >= 2 {
            print("Replacement and relaunch verified. PID \(originalPID!) → \(app.processIdentifier)."); exit(0)
        }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        if let windows = value(ax, kAXWindowsAttribute) as? [AXUIElement] {
            for window in windows {
                let elements = descendants(window)
                let names = elements.compactMap { e -> String? in
                    guard value(e, kAXRoleAttribute) as? String == kAXButtonRole else { return nil }
                    return value(e, kAXTitleAttribute) as? String
                }
                let title = value(window, kAXTitleAttribute) as? String ?? ""
                let summary = title + " " + names.joined(separator: ", ")
                if seenWindows.insert(summary).inserted { print(summary); fflush(stdout) }
                let availableMessage = elements.contains { element in
                    let text = (value(element, kAXValueAttribute) as? String ?? "") + (value(element, kAXTitleAttribute) as? String ?? "")
                    return text.localizedCaseInsensitiveContains("up to date") || text.localizedCaseInsensitiveContains("newest version")
                }
                if expect == "os", elements.contains(where: { element in
                    (value(element, kAXValueAttribute) as? String ?? "").localizedCaseInsensitiveContains("macOS version is too old")
                }), !clicked.contains("Install Update") {
                    print("Sparkle rejected the signed feed item's minimum macOS version."); exit(0)
                }
                if expect == "current", availableMessage, !clicked.contains("Install Update") {
                    print("No compatible newer update was offered."); exit(0)
                }
                for e in elements where value(e, kAXRoleAttribute) as? String == kAXButtonRole {
                    guard let label = value(e, kAXTitleAttribute) as? String else { continue }
                    if expect == "reject", ["OK","Close","Cancel Update"].contains(label), clicked.contains("Install Update"),
                       elements.contains(where: { elem in
                           let string = (value(elem,kAXValueAttribute) as? String ?? "") + (value(elem,kAXTitleAttribute) as? String ?? "")
                           return ["error","invalid","failed","corrupt","improperly signed"].contains { string.localizedCaseInsensitiveContains($0) }
                       }) {
                        _ = AXUIElementPerformAction(e, kAXPressAction as CFString); print("The installed app reported rejection."); exit(0)
                    }
                    if label == "Cancel" && !clicked.contains("Install Update") { continue }
                    let allowed: [String]
                    switch expect {
                    case "cancel": allowed = ["Install Update", "Cancel"]
                    case "reject": allowed = ["Install Update"]
                    case "accept": allowed = ["Install Update", "Install and Relaunch", "Install & Relaunch", "Relaunch"]
                    default: allowed = []
                    }
                    guard allowed.contains(label), !clicked.contains(label),
                          (value(e, kAXEnabledAttribute) as? Bool) == true else { continue }
                    if label.contains("Relaunch") {
                        // The installed binary and new PID below independently prove
                        // relaunch even if the old process disappears mid-AX call.
                        clicked.insert(label)
                        print("Invoking " + label); fflush(stdout)
                    }
                    let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
                    // Pressing Relaunch may terminate the old process before AX sends its reply.
                    if result == .success || (label.contains("Relaunch") && result == .cannotComplete) {
                        clicked.insert(label); print("Pressed " + label); fflush(stdout)
                        if expect == "cancel" && label == "Cancel" { exit(0) }
                    }
                }
            }
        }
    }
    Thread.sleep(forTimeInterval: 0.12)
}
print("Expected consent/relaunch was not observed."); exit(1)
