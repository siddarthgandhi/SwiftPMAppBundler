//
//  Subprocess.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import Foundation

let xcrun = URL(fileURLWithPath: "/usr/bin/xcrun")

/// Runs a tool, streaming its output; throws on a non-zero exit.
func run(_ tool: URL, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = tool
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure("\(tool.lastPathComponent) \(arguments.prefix(2).joined(separator: " ")) failed with exit code \(process.terminationStatus)")
    }
}

/// Runs a tool and returns its trimmed standard output.
func capture(_ tool: URL, _ arguments: [String], directory: URL? = nil) throws -> String {
    let process = Process()
    process.executableURL = tool
    process.arguments = arguments
    process.currentDirectoryURL = directory
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure("\(tool.lastPathComponent) \(arguments.prefix(2).joined(separator: " ")) failed with exit code \(process.terminationStatus)")
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// An error whose text is shown to the person running the command.
struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
