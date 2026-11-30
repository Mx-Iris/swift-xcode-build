import ArgumentParser

@main
struct SwiftXcodeBuild: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swift-xcode-build",
        abstract: "Build and test Xcode projects, and report what went wrong in a few lines.",
        discussion: """
            build and test run xcodebuild with a fresh result bundle, keep it and the whole log \
            under <derived data>/Logs/swift-xcode-build (the newest 10 runs), and print the errors, \
            warnings, and failed tests that the result bundle records. They exit with xcodebuild's \
            exit status, or 128 plus the signal that ended it.

            report prints a run's saved report again without building; compare shows what changed \
            between two runs. Name a run as latest, latest~N for the N-th before it, its name \
            (test-20261130T021500Z), or the path of one of its files.

            Other exit statuses: 64 for a mistake on the command line, 1 for a run that can't be \
            found, 70 when the command itself failed, such as an xcodebuild that would not start.
            """,
        version: "0.1.0",
        subcommands: [
            BuildSubcommand.self,
            TestSubcommand.self,
            SchemesSubcommand.self,
            AppPathSubcommand.self,
            ReportSubcommand.self,
            CompareSubcommand.self,
        ]
    )
}
