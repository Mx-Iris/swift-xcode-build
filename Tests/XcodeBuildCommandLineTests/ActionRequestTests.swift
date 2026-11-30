import System
import Testing
import XcodeBuild
import XcodeBuildCommandLine

struct `Rendering a request` {
    @Test(arguments: [
        (ActionKind.build(forTesting: false), "build"),
        (.build(forTesting: true), "build-for-testing"),
        (.test(withoutBuilding: false), "test"),
        (.test(withoutBuilding: true), "test-without-building"),
    ])
    func `each kind of run is its xcodebuild action`(kind: ActionKind, action: String) {
        let request = ActionRequest(kind: kind, scheme: "App")
        let command = request.makeBuildCommand(destination: .macOS(), resultBundlePath: "/tmp/run.xcresult")
        #expect(command.arguments == ["-scheme", "App", "-destination", "platform=macOS", "-resultBundlePath", "/tmp/run.xcresult", action])
    }

    @Test func `every option of a test run reaches xcodebuild, and the arguments after -- come last`() {
        let request = ActionRequest(
            kind: .test(withoutBuilding: false),
            container: .workspace("App.xcworkspace"),
            scheme: "App",
            configuration: "Debug",
            derivedDataPath: "/tmp/DerivedData",
            jobCount: 8,
            parallelTestingWorkerCount: 4,
            onlyTesting: ["AppTests/LoginTests"],
            skipTesting: ["AppTests/SlowTests"],
            testPlan: "Unit",
            additionalArguments: ["-jobs", "2"]
        )

        let command = request.makeBuildCommand(destination: .device(identifier: "UDID"), resultBundlePath: "/tmp/run.xcresult")

        #expect(command.arguments == [
            "-workspace", "App.xcworkspace",
            "-scheme", "App",
            "-configuration", "Debug",
            "-destination", "id=UDID",
            "-derivedDataPath", "/tmp/DerivedData",
            "-resultBundlePath", "/tmp/run.xcresult",
            "-testPlan", "Unit",
            "-only-testing", "AppTests/LoginTests",
            "-skip-testing", "AppTests/SlowTests",
            "-maximum-parallel-testing-workers", "4",
            "-jobs", "8",
            "test",
            "-jobs", "2",
        ])
    }

    @Test(arguments: [
        (ActionKind.build(forTesting: false), "BUILD", false),
        (.build(forTesting: true), "TEST BUILD", false),
        (.test(withoutBuilding: false), "TEST", true),
        (.test(withoutBuilding: true), "TEST EXECUTE", true),
    ])
    func `the status line names each kind of run the way xcodebuild does`(kind: ActionKind, statusName: String, isTesting: Bool) {
        #expect(kind.statusName == statusName)
        #expect(kind.isTesting == isTesting)
    }
}
