import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--scan-logs" where arguments.count == 3: exit(ScanChild.run(input: arguments[1], output: arguments[2]))
case "tasks-scan": exit(TasksScanCommand.run(arguments))
case "--init-cloudkit-schema": exit(SchemaCommand.run())
default: break
}

MainActor.assumeIsolated {
    if arguments.contains("--render") { exit(RenderCommand.run(arguments)) }
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { NSApplication.shared.run() }
}
