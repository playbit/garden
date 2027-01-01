// host/macos/cli/skill.swift: the skill of Garden.app for agents outside it
// (docs/vzrun.md 9), so that a person's agent knows how to reach Garden
// with nothing set up. The skill is a directory in the bundle,
// Contents/Resources/skill: host/macos/skill's files, SKILL.md, and a link,
// garden, to the bundle's own program of that name, which the text names
// (the Makefile puts both there). The app by itself's agent service links
// ~/.agents/skills/garden to that directory at its start (agent.swift).
import Foundation

// ~/.agents/skills/garden made a link to this app's skill: when nothing is
// there, and when a link is there to another Garden.app's skill, a path
// that ends as this one does, which is this app before it was moved or
// another copy of it, there or gone. A link to this app's is left as it
// is. Anything else there, a directory, a file, a link to another place,
// is a person's and is left alone, which the service's log says. Nor is a
// link made to an app that macOS runs from a temporary place, or by one that
// GARDEN_PROFILE gave another profile than its own: that is a test's, and the
// garden at the link would then reach another Garden than this.
func linkSkill() {
    let skills = (ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()) + "/.agents/skills"
    let link = skills + "/garden"
    let inBundle = "/Contents/Resources/skill"
    let target = bundle + inBundle
    let fm = FileManager.default
    guard home == URL(fileURLWithPath: ownProfile).resolvingSymlinksInPath().path else {
        agentSay("the profile \(home) is not this Garden.app's own: the skill is not linked")
        return
    }
    guard fm.fileExists(atPath: target + "/SKILL.md") else {
        agentSay("this Garden.app holds no skill at \(target): none is linked")
        return
    }
    // An app opened where it was unpacked, still quarantined, runs from a
    // place of macOS's own that is gone when it quits (App Translocation):
    // a link there would lead nowhere afterwards.
    if bundle.contains("/AppTranslocation/") {
        agentSay("this Garden.app runs from a temporary place of macOS's, \(bundle): the skill is not linked until the app is moved, to Applications say, and opened there")
        return
    }
    if let there = try? fm.destinationOfSymbolicLink(atPath: link) {
        if there == target { return }
        if !there.hasSuffix(inBundle) {
            agentSay("\(link) links to \(there), which is no Garden.app's skill: a person's, left as it is")
            return
        }
        do { try fm.removeItem(atPath: link) } catch {
            agentSay("cannot replace the link \(link): \(error)")
            return
        }
    } else if (try? fm.attributesOfItem(atPath: link)) != nil {
        agentSay("\(link) is no link of Garden.app's: a person's, left as it is")
        return
    }
    do {
        try fm.createDirectory(atPath: skills, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: target)
        agentSay("linked the skill \(link) to \(target)")
    } catch {
        agentSay("cannot link \(link) to \(target): \(error)")
    }
}
