import Foundation

// Entry point: parse arguments, run the CLI as a task, and cancel that task on Ctrl-C so the
// video reader and Vision stop promptly and progress output ends cleanly.
let cliArguments = Array(CommandLine.arguments.dropFirst())
let cliTask = Task { await CLI.run(arguments: cliArguments) }
// Kept alive for the process lifetime; installed from a nonisolated context (see CLI.cancelOnSigint).
let sigintSource = CLI.cancelOnSigint(cliTask)

exit(await cliTask.value)
