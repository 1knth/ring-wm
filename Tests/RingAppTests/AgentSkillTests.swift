import Foundation
import Testing
@testable import RingApp

private func makeTempDirectory() throws -> String {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ring-agent-skill-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
}

@Test func skillFileMatchesEmbeddedContentAndFrontmatter() throws {
    let fileURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("skills/ring/SKILL.md")
    let diskContent = try String(contentsOf: fileURL, encoding: .utf8)
    #expect(diskContent == AgentSkill.content)

    let lines = diskContent.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.first == "---")
    let closingIndex = try #require(lines.dropFirst().firstIndex(of: "---"))
    let frontmatter = lines[1..<closingIndex]
    #expect(frontmatter.contains("name: ring"))
    #expect(frontmatter.contains { $0.hasPrefix("description: ") && $0.count > "description: ".count })
}

@Test func installTargetsDefaultAndConditionalAgentDirectories() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    let initial = try AgentSkill.install(home: home, fileManager: fm)
    let agentsFile = (home as NSString).appendingPathComponent(".agents/skills/ring/SKILL.md")
    let claudeFile = (home as NSString).appendingPathComponent(".claude/skills/ring/SKILL.md")
    let codexFile = (home as NSString).appendingPathComponent(".codex/skills/ring/SKILL.md")

    #expect(initial == [agentsFile])
    #expect(try String(contentsOfFile: agentsFile, encoding: .utf8) == AgentSkill.content)
    #expect(!fm.fileExists(atPath: claudeFile))
    #expect(!fm.fileExists(atPath: codexFile))

    try fm.createDirectory(atPath: (home as NSString).appendingPathComponent(".claude"), withIntermediateDirectories: true)
    let withClaude = try AgentSkill.install(home: home, fileManager: fm)
    #expect(withClaude == [agentsFile, claudeFile])
    #expect(try String(contentsOfFile: claudeFile, encoding: .utf8) == AgentSkill.content)
    #expect(!fm.fileExists(atPath: codexFile))

    try fm.createDirectory(atPath: (home as NSString).appendingPathComponent(".codex"), withIntermediateDirectories: true)
    let withAll = try AgentSkill.install(home: home, fileManager: fm)
    #expect(withAll == [agentsFile, claudeFile, codexFile])
    #expect(try String(contentsOfFile: codexFile, encoding: .utf8) == AgentSkill.content)

    let customDir = (home as NSString).appendingPathComponent("custom-skills")
    let customInstalled = try AgentSkill.install(home: home, customDir: customDir, fileManager: fm)
    let customFile = (customDir as NSString).appendingPathComponent("ring/SKILL.md")
    #expect(customInstalled == [customFile])
    #expect(try String(contentsOfFile: customFile, encoding: .utf8) == AgentSkill.content)
}

@Test func uninstallRemovesRingSkillAndEmptyDirectoryWithoutTouchingSiblings() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    try fm.createDirectory(atPath: (home as NSString).appendingPathComponent(".claude"), withIntermediateDirectories: true)
    let siblingDir = (home as NSString).appendingPathComponent(".agents/skills/other")
    let siblingFile = (siblingDir as NSString).appendingPathComponent("SKILL.md")
    try fm.createDirectory(atPath: siblingDir, withIntermediateDirectories: true)
    try "sibling".write(toFile: siblingFile, atomically: true, encoding: .utf8)

    let installed = try AgentSkill.install(home: home, fileManager: fm)
    #expect(installed.count == 2)

    let removed = try AgentSkill.uninstall(home: home, fileManager: fm)
    #expect(removed == installed)

    for path in installed {
        #expect(!fm.fileExists(atPath: path))
        #expect(!fm.fileExists(atPath: (path as NSString).deletingLastPathComponent))
    }
    #expect(fm.fileExists(atPath: siblingFile))
    #expect(try String(contentsOfFile: siblingFile, encoding: .utf8) == "sibling")

    let secondUninstall = try AgentSkill.uninstall(home: home, fileManager: fm)
    #expect(secondUninstall.isEmpty)
}

@Test func commandLineToolParsesAndRunsSkillCommands() throws {
    #expect(try AgentSkill.parse([]) == .show)
    #expect(try AgentSkill.parse(["show"]) == .show)
    #expect(try AgentSkill.parse(["install"]) == .install(dir: nil))
    #expect(try AgentSkill.parse(["install", "--dir", "/tmp/skills"]) == .install(dir: "/tmp/skills"))
    #expect(try AgentSkill.parse(["uninstall"]) == .uninstall(dir: nil))
    #expect(try AgentSkill.parse(["uninstall", "--dir", "/tmp/skills"]) == .uninstall(dir: "/tmp/skills"))
    #expect(try AgentSkill.parse(["--help"]) == .help)

    #expect(throws: AgentSkill.CLIError.self) { try AgentSkill.parse(["unknown"]) }
    #expect(throws: AgentSkill.CLIError.self) { try AgentSkill.parse(["show", "extra"]) }
    #expect(throws: AgentSkill.CLIError.self) { try AgentSkill.parse(["install", "--dir"]) }
    #expect(throws: AgentSkill.CLIError.self) { try AgentSkill.parse(["install", "--bogus"]) }
    #expect(throws: AgentSkill.CLIError.self) { try AgentSkill.parse(["uninstall", "--dir"]) }

    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }
    let customDir = (home as NSString).appendingPathComponent("cli-skills")

    var output: [String] = []
    var errors: [String] = []

    #expect(AgentSkill.runCLI(arguments: [], home: home, fileManager: fm, write: { output.append($0) }, writeError: { errors.append($0) }) == 0)
    #expect(output == [String(AgentSkill.content.dropLast())])
    #expect(errors.isEmpty)

    output.removeAll()
    #expect(AgentSkill.runCLI(arguments: ["uninstall"], home: home, fileManager: fm, write: { output.append($0) }, writeError: { errors.append($0) }) == 0)
    #expect(output == ["no ring skill installed"])

    output.removeAll()
    #expect(AgentSkill.runCLI(arguments: ["install", "--dir", customDir], home: home, fileManager: fm, write: { output.append($0) }, writeError: { errors.append($0) }) == 0)
    let installedFile = (customDir as NSString).appendingPathComponent("ring/SKILL.md")
    #expect(output == [installedFile])
    #expect(fm.fileExists(atPath: installedFile))

    output.removeAll()
    #expect(AgentSkill.runCLI(arguments: ["uninstall", "--dir", customDir], home: home, fileManager: fm, write: { output.append($0) }, writeError: { errors.append($0) }) == 0)
    #expect(output == [installedFile])
    #expect(!fm.fileExists(atPath: installedFile))

    output.removeAll()
    #expect(AgentSkill.runCLI(arguments: ["bogus"], home: home, fileManager: fm, write: { output.append($0) }, writeError: { errors.append($0) }) == 1)
    #expect(output.isEmpty)
    #expect(errors.count == 1 && errors[0].contains("unknown subcommand bogus"))

    #expect(CommandLineTool.usage.contains("skill [show|install|uninstall]"))
    #expect(CommandLineTool.run(["skill", "install", "--dir", customDir]) == 0)
    #expect(fm.fileExists(atPath: installedFile))
    #expect(CommandLineTool.run(["skill", "uninstall", "--dir", customDir]) == 0)
    #expect(!fm.fileExists(atPath: installedFile))
    #expect(CommandLineTool.run(["skill", "bogus"]) == 1)

    #expect(throws: AgentSkill.CLIError(description: "--dir requires a path")) {
        try AgentSkill.parse(["install", "--dir", ""])
    }
    #expect(throws: AgentSkill.CLIError(description: "--dir requires a path")) {
        try AgentSkill.parse(["uninstall", "--dir", ""])
    }
}

@Test func installReplacesBrokenSymlinkWithRealDirectory() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    let skillsDir = (home as NSString).appendingPathComponent(".agents/skills")
    let ringDir = (skillsDir as NSString).appendingPathComponent("ring")
    try fm.createDirectory(atPath: skillsDir, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: ringDir, withDestinationPath: "/nonexistent/ring-skill-target")

    let installed = try AgentSkill.install(home: home, fileManager: fm)
    let skillFile = (ringDir as NSString).appendingPathComponent("SKILL.md")
    #expect(installed == [skillFile])
    let attrs = try fm.attributesOfItem(atPath: ringDir)
    #expect((attrs[.type] as? FileAttributeType) == .typeDirectory)
    #expect(try String(contentsOfFile: skillFile, encoding: .utf8) == AgentSkill.content)
}

@Test func uninstallUnlinksSymlinkedDirectoryWithoutTouchingTarget() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    let externalDir = (home as NSString).appendingPathComponent("external-ring")
    let externalSkill = (externalDir as NSString).appendingPathComponent("SKILL.md")
    try fm.createDirectory(atPath: externalDir, withIntermediateDirectories: true)
    try "external skill".write(toFile: externalSkill, atomically: true, encoding: .utf8)

    let skillsDir = (home as NSString).appendingPathComponent(".agents/skills")
    let ringLink = (skillsDir as NSString).appendingPathComponent("ring")
    try fm.createDirectory(atPath: skillsDir, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: ringLink, withDestinationPath: externalDir)

    let removed = try AgentSkill.uninstall(home: home, fileManager: fm)
    #expect(removed == [ringLink])
    #expect((try? fm.attributesOfItem(atPath: ringLink)) == nil)
    #expect(fm.fileExists(atPath: externalSkill))
    #expect(try String(contentsOfFile: externalSkill, encoding: .utf8) == "external skill")
}

@Test func uninstallRemovesCrossLinkedClaudeSymlinkWithoutLeavingDanglingLink() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    let agentsRing = (home as NSString).appendingPathComponent(".agents/skills/ring")
    let agentsSkill = (agentsRing as NSString).appendingPathComponent("SKILL.md")
    try fm.createDirectory(atPath: agentsRing, withIntermediateDirectories: true)
    try AgentSkill.content.write(toFile: agentsSkill, atomically: true, encoding: .utf8)

    let claudeSkills = (home as NSString).appendingPathComponent(".claude/skills")
    let claudeRing = (claudeSkills as NSString).appendingPathComponent("ring")
    try fm.createDirectory(atPath: claudeSkills, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: claudeRing, withDestinationPath: agentsRing)

    let removed = try AgentSkill.uninstall(home: home, fileManager: fm)
    #expect(removed == [agentsSkill, claudeRing])
    #expect((try? fm.attributesOfItem(atPath: agentsRing)) == nil)
    #expect((try? fm.attributesOfItem(atPath: claudeRing)) == nil)
}

@Test func isInstalledTracksInstallAndUninstallAcrossTargets() throws {
    let fm = FileManager.default
    let home = try makeTempDirectory()
    defer { try? fm.removeItem(atPath: home) }

    #expect(!AgentSkill.isInstalled(home: home, fileManager: fm))

    _ = try AgentSkill.install(home: home, fileManager: fm)
    #expect(AgentSkill.isInstalled(home: home, fileManager: fm))

    try fm.createDirectory(atPath: (home as NSString).appendingPathComponent(".claude"), withIntermediateDirectories: true)
    #expect(!AgentSkill.isInstalled(home: home, fileManager: fm))

    _ = try AgentSkill.install(home: home, fileManager: fm)
    #expect(AgentSkill.isInstalled(home: home, fileManager: fm))

    _ = try AgentSkill.uninstall(home: home, fileManager: fm)
    #expect(!AgentSkill.isInstalled(home: home, fileManager: fm))

    let customDir = (home as NSString).appendingPathComponent("custom-skills")
    #expect(!AgentSkill.isInstalled(home: home, customDir: customDir, fileManager: fm))
    _ = try AgentSkill.install(home: home, customDir: customDir, fileManager: fm)
    #expect(AgentSkill.isInstalled(home: home, customDir: customDir, fileManager: fm))
    _ = try AgentSkill.uninstall(home: home, customDir: customDir, fileManager: fm)
    #expect(!AgentSkill.isInstalled(home: home, customDir: customDir, fileManager: fm))
}
