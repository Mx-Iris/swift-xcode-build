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

            Other exit statuses: 64 for a mistake on the command line, 70 when the command itself \
            failed, such as an xcodebuild that would not start.
            """,
        version: "0.1.0",
        subcommands: [
            BuildSubcommand.self,
            TestSubcommand.self,
            SchemesSubcommand.self,
            AppPathSubcommand.self,
        ]
    )
}
