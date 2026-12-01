import AgentStudioInfrastructure
import AgentStudioTestHarness
import AgentStudioTestSupport
import Foundation
import Testing

@Suite("CI Swift build inputs script")
struct CISwiftBuildInputsScriptTests {
    @Test("input verifier is present and has valid shell syntax")
    func inputVerifierExists() async throws {
        let path = "scripts/ci-swift-build-inputs.sh"
        #expect(FileManager.default.fileExists(atPath: path))
        let result = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/bash"), arguments: ["-n", path])
        #expect(result.terminationStatus == 0)
    }

    @Test("fingerprint compatibility inputs and source manifest are distinct")
    func fingerprintAndManifest() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let original = try await fixture.inventory("original")
        for (name, value) in [
            ("CI_SWIFT_COMPILER_VERSION", "compiler-change"),
            ("CI_SWIFT_XCODE_BUILD", "xcode-change"),
            ("CI_SWIFT_SDK_BUILD", "sdk-change"),
            ("MACOSX_DEPLOYMENT_TARGET", "27.0"),
            ("CI_SWIFT_CONFIGURATION", "release"),
            ("CI_SWIFT_GHOSTTY_GITLINK", "ghostty-change"),
            ("CI_SWIFT_ZMX_GITLINK", "zmx-change"),
            ("EXTRA_SWIFT_TEST_ARGS", "-DCHANGE"),
            ("SWIFT_BUILD_STATS_DIR", fixture.root.appendingPathComponent("different-stats").path),
        ] {
            let changed = try await fixture.inventory(name, extra: [name: value])
            #expect(changed.prefix != original.prefix, "\(name) did not change fingerprint")
        }
        for path in [
            "Package.swift", "Package.resolved", "Frameworks/GhosttyKit.xcframework/binary",
            "compilation-policy.sh", "sandbox-policy.sh", "verifier.sh",
        ] {
            let file = fixture.root.appendingPathComponent(path)
            let prior = try String(contentsOf: file, encoding: .utf8)
            try (prior + "\n# changed\n").write(to: file, atomically: true, encoding: .utf8)
            #expect(
                try await fixture.inventory("changed").prefix != original.prefix, "\(path) did not change fingerprint")
            try prior.write(to: file, atomically: true, encoding: .utf8)
        }
        try "let example = 2".write(to: fixture.source, atomically: true, encoding: .utf8)
        let sourceChange = try await fixture.inventory("source-change")
        #expect(sourceChange.prefix == original.prefix)
        #expect(sourceChange.digest != original.digest)
    }

    @Test("a test lane inventory registration preserves compilation compatibility")
    func laneInventoryRegistrationPreservesCompilationCompatibility() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let original = try await fixture.inventory("original")
        let helper = fixture.root.appendingPathComponent("prebuild-helper.sh")
        let helperText = try String(contentsOf: helper, encoding: .utf8)
        try (helperText + "\nlarge|InventoryRegistrationExampleTests|concurrent\n")
            .write(to: helper, atomically: true, encoding: .utf8)

        let registered = try await fixture.inventory("registered")

        #expect(registered.prefix == original.prefix)
        let disposition = try await fixture.run("verify", original.path.path, registered.path.path)
        #expect(disposition.hasPrefix("warm "))
        #expect(FileManager.default.fileExists(atPath: fixture.marker.path))
    }

    @Test("disabled statistics requests share their effective policy and enabled statistics do not")
    func effectiveStatisticsSettingsDetermineCompatibility() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let disabled = try await fixture.inventory("disabled", extra: ["SWIFT_BUILD_STATS_DIR": "relative-one"])
        let alsoDisabled = try await fixture.inventory(
            "also-disabled", extra: ["SWIFT_BUILD_STATS_DIR": "relative-two"])
        #expect(disabled.prefix == alsoDisabled.prefix)

        let enabled = try await fixture.inventory(
            "enabled", extra: ["SWIFT_BUILD_STATS_DIR": fixture.root.appendingPathComponent("statistics").path])
        #expect(enabled.prefix != disabled.prefix)
        let seed = try await fixture.inventory("seed")
        let disposition = try await fixture.run("verify", seed.path.path, enabled.path.path)
        #expect(disposition.hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
    }

    @Test("a changed compilation policy is rejected even when its resolved flags are unchanged")
    func changedCompilationPolicyRequiresColdBuild() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let seed = try await fixture.inventory("seed")
        let policy = fixture.root.appendingPathComponent("compilation-policy.sh")
        let original = try String(contentsOf: policy, encoding: .utf8)
        try (original + "\n# policy revision\n").write(to: policy, atomically: true, encoding: .utf8)
        let current = try await fixture.inventory("current")

        let disposition = try await fixture.run("verify", seed.path.path, current.path.path)

        #expect(disposition.hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
    }

    @Test("an unavailable compilation policy cannot verify a restored seed")
    func unavailableCompilationPolicyRequiresColdBuild() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let seed = try await fixture.inventory("seed")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("compilation-policy.sh"))
        let currentPath = fixture.root.appendingPathComponent("unavailable-policy.json")
        _ = try await fixture.run("inventory", currentPath.path, expectedExitCode: 1)

        let disposition = try await fixture.run("verify", seed.path.path, currentPath.path)

        #expect(disposition.hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
        #expect(FileManager.default.fileExists(atPath: fixture.unrelated.path))
    }

    @Test("build and compiler statistics outputs do not change compatibility")
    func generatedOutputsDoNotChangeFingerprint() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let statisticsDirectory = fixture.root.appendingPathComponent("compiler-stats")
        let environment = ["SWIFT_BUILD_STATS_DIR": statisticsDirectory.path]
        let before = try await fixture.run("fingerprint", extra: environment)

        let objectDirectory = fixture.root.appendingPathComponent("build/debug/objects")
        try FileManager.default.createDirectory(at: objectDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: statisticsDirectory, withIntermediateDirectories: true)
        try Data("object".utf8).write(to: objectDirectory.appendingPathComponent("Example.o"))
        try Data("statistics".utf8).write(to: statisticsDirectory.appendingPathComponent("Example.stats"))

        let after = try await fixture.run("fingerprint", extra: environment)
        #expect(after == before)
    }

    @Test("unchanged generated resource files regain their seed time")
    func generatedResourceRestamp() async throws {
        try await assertUnchangedInputRestamped("Sources/AgentStudio/Resources/BridgeWeb/index.html")
    }

    @Test("warm receipt counts Swift content changes against the verified seed and names the tested tree")
    func warmReceiptAccountsForTestedTree() async throws {
        for (transition, expectedChanges) in [("unchanged", 0), ("content", 1), ("added-source", 1)] {
            let fixture = try SwiftInputFixture()
            defer { fixture.remove() }
            let seed = try await fixture.inventory("seed")
            try fixture.apply(transition, seed: seed)
            let current = try await fixture.inventory(
                "current", extra: ["CI_SWIFT_PRODUCER_COMMIT": "tested-merge-tree"])
            let receipt = try await fixture.run(
                "restamp", seed.path.path, current.path.path, includeDiagnostics: true)
            #expect(receipt.hasPrefix("warm "))
            #expect(receipt.contains("lane-report swift_cache_seed_commit=producer"))
            #expect(receipt.contains("lane-report swift_cache_tested_tree=tested-merge-tree"))
            #expect(receipt.contains("lane-report swift_cache_changed_swift_inputs=\(expectedChanges)"))
        }
    }

    @Test("resource-only changes stay warm without claiming a Swift input change")
    func resourceChangeLeavesSwiftInputCountUnchanged() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_100)], ofItemAtPath: fixture.resource.path)
        let seed = try await fixture.inventory("seed")
        try "changed resource".write(to: fixture.resource, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_200)], ofItemAtPath: fixture.resource.path)
        let current = try await fixture.inventory("current")

        let receipt = try await fixture.run(
            "restamp", seed.path.path, current.path.path, includeDiagnostics: true)

        #expect(receipt.hasPrefix("warm "))
        #expect(receipt.contains("lane-report swift_cache_changed_swift_inputs=0"))
        let restored = try await fixture.inventory("restored")
        let resourcePath = "Sources/AgentStudio/Resources/BridgeWeb/index.html"
        #expect(restored.modificationTimes[resourcePath] == current.modificationTimes[resourcePath])
        #expect(restored.modificationTimes[resourcePath] != seed.modificationTimes[resourcePath])
    }

    @Test("unchanged copied framework files regain their seed time")
    func copiedFrameworkRestamp() async throws {
        try await assertUnchangedInputRestamped("Frameworks/GhosttyKit.xcframework/binary")
    }

    private func assertUnchangedInputRestamped(_ relativePath: String) async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        try await fixture.trackOnlySourceFile()
        let environment = ["CI_SWIFT_ALL_FILES": "0"]
        let seed = try await fixture.inventory("seed", extra: environment)
        let seedTime = try #require(seed.modificationTimes[relativePath])

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_777)],
            ofItemAtPath: fixture.root.appendingPathComponent(relativePath).path)
        let current = try await fixture.inventory("current", extra: environment)
        #expect(current.modificationTimes[relativePath] != seedTime)

        let result = try await fixture.run(
            "restamp", seed.path.path, current.path.path, extra: environment)
        #expect(result.hasPrefix("warm "))
        let restored = try await fixture.inventory("restored", extra: environment)
        #expect(restored.modificationTimes[relativePath] == seedTime)
    }

    @Test("verification follows the independent transition table")
    func transitionTable() async throws {
        let rows: [(String, Bool)] = [
            ("unchanged", false), ("content", false), ("added-source", false),
            ("resource-added", true), ("resource-deleted", true), ("resource-renamed", true),
            ("resource-kind", true), ("resource-mode", true), ("source-deleted", true),
            ("source-renamed", true), ("malformed", true), ("duplicate", true),
            ("path-escape", true), ("scheme", true), ("collision", true),
        ]
        for (transition, coldExpected) in rows {
            let fixture = try SwiftInputFixture()
            defer { fixture.remove() }
            let seed = try await fixture.inventory("seed")
            try fixture.apply(transition, seed: seed)
            let current = try await fixture.inventory("current")
            let result = try await fixture.run("verify", seed.path.path, current.path.path)
            #expect(result.hasPrefix(coldExpected ? "cold " : "warm "), "\(transition): \(result)")
            #expect(FileManager.default.fileExists(atPath: fixture.marker.path) != coldExpected)
            #expect(FileManager.default.fileExists(atPath: fixture.unrelated.path))
            if !coldExpected {
                let stamped = try await fixture.run("restamp", seed.path.path, current.path.path)
                #expect(stamped.hasPrefix("warm "), "\(transition): \(stamped)")
            }
        }
    }

    @Test("a symlink outside admitted roots and an unrepresentable seed time discard the build")
    func unsafeSymlinkAndStamp() async throws {
        let linkFixture = try SwiftInputFixture()
        defer { linkFixture.remove() }
        let linkSeed = try await linkFixture.inventory("seed")
        try FileManager.default.createSymbolicLink(
            at: linkFixture.root.appendingPathComponent("Sources/Outside.swift"),
            withDestinationURL: linkFixture.unrelated
        )
        let missingCurrent = linkFixture.root.appendingPathComponent("missing-current.json")
        _ = try await linkFixture.run("inventory", missingCurrent.path, expectedExitCode: 1)
        #expect(try await linkFixture.run("verify", linkSeed.path.path, missingCurrent.path).hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: linkFixture.marker.path))
        #expect(FileManager.default.fileExists(atPath: linkFixture.unrelated.path))

        let stampFixture = try SwiftInputFixture()
        defer { stampFixture.remove() }
        let stampSeed = try await stampFixture.inventory("seed")
        let current = try await stampFixture.inventory("current")
        try await stampFixture.setUnrepresentableSeedTime(stampSeed.path)
        #expect(try await stampFixture.run("verify", stampSeed.path.path, current.path.path).hasPrefix("warm "))
        #expect(try await stampFixture.run("restamp", stampSeed.path.path, current.path.path).hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: stampFixture.marker.path))
    }

    @Test("trusted producer ref and cache namespace default closed and accept only configured identity")
    func trustedIdentityInputs() async throws {
        let experimentRef = "refs/heads/ci-experiment/swift-build-cache-acceptance"
        let experimentNamespace = "swift-build-exp-"
        let rows: [TrustedIdentityScenario] = [
            .init(
                producerRef: experimentRef, seedNamespace: "swift-build-v1-",
                verifierEnvironment: [:], shouldWarm: false),
            .init(
                producerRef: "refs/heads/main", seedNamespace: experimentNamespace,
                verifierEnvironment: [:], shouldWarm: false),
            .init(
                producerRef: experimentRef, seedNamespace: experimentNamespace,
                verifierEnvironment: [
                    "CI_SWIFT_TRUSTED_PRODUCER_REF": experimentRef,
                    "CI_SWIFT_CACHE_NAMESPACE": experimentNamespace,
                ], shouldWarm: true),
            .init(
                producerRef: experimentRef, seedNamespace: experimentNamespace,
                verifierEnvironment: [
                    "CI_SWIFT_TRUSTED_PRODUCER_REF": "refs/heads/another-branch",
                    "CI_SWIFT_CACHE_NAMESPACE": experimentNamespace,
                ], shouldWarm: false),
            .init(
                producerRef: experimentRef, seedNamespace: experimentNamespace,
                verifierEnvironment: [
                    "CI_SWIFT_TRUSTED_PRODUCER_REF": experimentRef,
                    "CI_SWIFT_CACHE_NAMESPACE": "swift-build-other-",
                ], shouldWarm: false),
        ]

        for row in rows {
            let fixture = try SwiftInputFixture()
            defer { fixture.remove() }
            let seed = try await fixture.inventory(
                "seed",
                extra: [
                    "CI_SWIFT_PRODUCER_REF": row.producerRef,
                    "CI_SWIFT_CACHE_NAMESPACE": row.seedNamespace,
                ])
            let current = try await fixture.inventory(
                "current",
                extra: [
                    "CI_SWIFT_CACHE_NAMESPACE": row.seedNamespace
                ])
            let result = try await fixture.run(
                "verify", seed.path.path, current.path.path, extra: row.verifierEnvironment)
            #expect(result.hasPrefix(row.shouldWarm ? "warm " : "cold "))
            #expect(FileManager.default.fileExists(atPath: fixture.marker.path) == row.shouldWarm)
        }
    }

    @Test("excluded non-SwiftPM AgentPackage files do not invalidate the Swift build seed")
    func excludedAgentPackageFilesStayWarm() async throws {
        let fixture = try SwiftInputFixture()
        defer { fixture.remove() }
        let seed = try await fixture.inventory("seed")

        let providerDir = fixture.root.appendingPathComponent(
            "Sources/AgentStudio/Resources/AgentPackage/providers/agy/hooks")
        try FileManager.default.createDirectory(at: providerDir, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(
            to: providerDir.appendingPathComponent("agentstudio-agy-hook.sh"), atomically: true, encoding: .utf8)

        let current = try await fixture.inventory("current")
        let result = try await fixture.run("verify", seed.path.path, current.path.path)
        #expect(result.hasPrefix("warm "), "Expected warm for excluded AgentPackage addition, got: \(result)")
        #expect(FileManager.default.fileExists(atPath: fixture.marker.path))
    }

    @Test("provenance-verified cold wipe preserves SwiftPM checkouts and artifacts while untrusted wipes everything")
    func selectiveColdWipeRespectsProvenance() async throws {
        let verifiedFixture = try SwiftInputFixture()
        defer { verifiedFixture.remove() }
        let artifact = verifiedFixture.root.appendingPathComponent("build/artifacts/CLibGit2Local.xcframework")
        let checkout = verifiedFixture.root.appendingPathComponent("build/checkouts/agentstudio-git/README.md")
        try FileManager.default.createDirectory(
            at: artifact.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: checkout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "xcframework".write(to: artifact, atomically: true, encoding: .utf8)
        try "checkout".write(to: checkout, atomically: true, encoding: .utf8)

        let seed = try await verifiedFixture.inventory("seed")
        try verifiedFixture.apply("source-deleted", seed: seed)
        let current = try await verifiedFixture.inventory("current")
        let result = try await verifiedFixture.run("verify", seed.path.path, current.path.path)
        #expect(result.hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: verifiedFixture.marker.path))
        #expect(FileManager.default.fileExists(atPath: artifact.path))
        #expect(FileManager.default.fileExists(atPath: checkout.path))

        let untrustedFixture = try SwiftInputFixture()
        defer { untrustedFixture.remove() }
        let untrustedArtifact = untrustedFixture.root.appendingPathComponent(
            "build/artifacts/CLibGit2Local.xcframework")
        try FileManager.default.createDirectory(
            at: untrustedArtifact.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "untrusted".write(to: untrustedArtifact, atomically: true, encoding: .utf8)
        let untrustedSeed = try await untrustedFixture.inventory(
            "seed", extra: ["CI_SWIFT_PRODUCER_REF": "refs/heads/untrusted"])
        let untrustedCurrent = try await untrustedFixture.inventory("current")
        let untrustedResult = try await untrustedFixture.run(
            "verify", untrustedSeed.path.path, untrustedCurrent.path.path)
        #expect(untrustedResult.hasPrefix("cold "))
        #expect(!FileManager.default.fileExists(atPath: untrustedFixture.marker.path))
        #expect(!FileManager.default.fileExists(atPath: untrustedArtifact.path))
    }

    @Test("CI Swift package resolve helper retries transient download failures and respects sandbox and bounds")
    func resolveHelperRetriesTransientFailures() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ci-resolve-\(UUIDv7.generate().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let countFile = dir.appendingPathComponent("attempts")
        let argsFile = dir.appendingPathComponent("args")
        let fakeSwift = dir.appendingPathComponent("fake-swift")
        let scriptBody = """
            #!/usr/bin/env bash
            printf '%s\n' "$*" > "\(argsFile.path)"
            count=0
            [ -f "\(countFile.path)" ] && count=$(cat "\(countFile.path)")
            count=$((count + 1))
            printf '%s' "$count" > "\(countFile.path)"
            if (( count < ${FAKE_SWIFT_PASS_ON_ATTEMPT:-3} )); then
              echo "error: failed downloading CLibGit2Local.xcframework.zip: badResponseStatusCode(618)" >&2
              exit 42
            fi
            exit 0
            """
        try scriptBody.write(to: fakeSwift, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSwift.path)

        let syntax = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["-n", "scripts/ci-swift-resolve-packages.sh"])
        #expect(syntax.terminationStatus == 0)

        let buildPath = dir.appendingPathComponent("build").path
        let sandboxPolicy = dir.appendingPathComponent("sandbox-policy.sh")
        try "swift_package_sandbox_arguments() { printf '%s\\n' '--disable-sandbox'; }\n".write(
            to: sandboxPolicy, atomically: true, encoding: .utf8)
        let run = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/ci-swift-resolve-packages.sh"],
            environment: testProcessEnvironmentWithoutLaneState(overrides: [
                "SWIFT_BUILD_DIR": buildPath,
                "CI_SWIFT_RESOLVE_SWIFT_BIN": fakeSwift.path,
                "CI_SWIFT_RESOLVE_MAX_ATTEMPTS": "4",
                "CI_SWIFT_RESOLVE_BACKOFF_SECONDS": "0 0 0",
                "CI_SWIFT_SANDBOX_POLICY_PATH": sandboxPolicy.path,
            ]))
        #expect(run.terminationStatus == 0)
        #expect(try String(contentsOf: countFile, encoding: .utf8) == "3")
        let recordedArgs = try String(contentsOf: argsFile, encoding: .utf8)
        #expect(recordedArgs.contains("package resolve --disable-sandbox --build-path \(buildPath)"))

        try? FileManager.default.removeItem(at: countFile)
        let exhausted = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/ci-swift-resolve-packages.sh"],
            environment: testProcessEnvironmentWithoutLaneState(overrides: [
                "SWIFT_BUILD_DIR": buildPath,
                "CI_SWIFT_RESOLVE_SWIFT_BIN": fakeSwift.path,
                "CI_SWIFT_RESOLVE_MAX_ATTEMPTS": "2",
                "CI_SWIFT_RESOLVE_BACKOFF_SECONDS": "   ",
                "FAKE_SWIFT_PASS_ON_ATTEMPT": "99",
            ]))
        #expect(exhausted.terminationStatus == 42)
        #expect(try String(contentsOf: countFile, encoding: .utf8) == "2")
    }
}

private struct TrustedIdentityScenario {
    let producerRef: String
    let seedNamespace: String
    let verifierEnvironment: [String: String]
    let shouldWarm: Bool
}

private struct SwiftInputManifest {
    let path: URL
    let prefix: String
    let digest: String
    let modificationTimes: [String: Int64]
}

private final class SwiftInputFixture {
    let root: URL
    let source: URL
    let resource: URL
    let marker: URL
    let unrelated: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ci-inputs-\(UUIDv7.generate().uuidString)")
        source = root.appendingPathComponent("Sources/Example.swift")
        resource = root.appendingPathComponent("Sources/AgentStudio/Resources/BridgeWeb/index.html")
        marker = root.appendingPathComponent("build/marker")
        unrelated = root.appendingPathComponent("unrelated")
        for path in ["Sources/AgentStudio/Resources/BridgeWeb", "Tests", "Frameworks/GhosttyKit.xcframework", "build"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for (path, value) in [
            ("Package.swift", "package"), ("Package.resolved", "resolved"),
            ("prebuild-helper.sh", "prebuild"), ("verifier.sh", "verifier"),
            ("sandbox-policy.sh", "swift_package_sandbox_arguments() { return 0; }\n"),
            ("Sources/Example.swift", "let example = 1"),
            ("Sources/AgentStudio/Resources/BridgeWeb/index.html", "one"),
            ("Frameworks/GhosttyKit.xcframework/binary", "binary"), ("build/marker", "keep"),
            ("unrelated", "keep"),
        ] {
            try value.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "scripts/swift-compilation-policy.sh"),
            to: root.appendingPathComponent("compilation-policy.sh"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: source.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func trackOnlySourceFile() async throws {
        let git = try await TestToolResolver.resolved().git
        let rootPath = root.path
        let gitCommands = [
            ["-C", rootPath, "init", "-q"],
            ["-C", rootPath, "add", "Sources/Example.swift"],
        ]
        let exitCodes = try await withoutBlockingCooperativePool {
            try gitCommands.map { arguments in
                let process = Process()
                process.executableURL = git
                process.arguments = arguments
                try TestToolResolver.launch(process)
                process.waitUntilExit()
                TestToolResolver.recordFailedExit(process)
                return process.terminationStatus
            }
        }
        #expect(exitCodes == [0, 0])
    }

    func run(
        _ arguments: String..., extra: [String: String] = [:], expectedExitCode: Int32 = 0,
        includeDiagnostics: Bool = false
    ) async throws -> String {
        let environment = testProcessEnvironmentWithoutLaneState(
            overrides: [
                "CI_SWIFT_ROOT": root.path,
                "CI_SWIFT_BUILD_PATH": root.appendingPathComponent("build").path,
                "CI_SWIFT_ALL_FILES": "1",
                "CI_SWIFT_VERIFIER_PATH": root.appendingPathComponent("verifier.sh").path,
                "CI_SWIFT_COMPILATION_POLICY_PATH": root.appendingPathComponent("compilation-policy.sh").path,
                "CI_SWIFT_SANDBOX_POLICY_PATH": root.appendingPathComponent("sandbox-policy.sh").path,
                "CI_SWIFT_COMPILER_VERSION": "swift-fixture", "CI_SWIFT_XCODE_BUILD": "xcode-fixture",
                "CI_SWIFT_SDK_BUILD": "sdk-fixture", "CI_SWIFT_GHOSTTY_GITLINK": "ghostty-fixture",
                "CI_SWIFT_ZMX_GITLINK": "zmx-fixture", "CI_SWIFT_PRODUCER_COMMIT": "producer",
                "CI_SWIFT_PRODUCER_RUN": "10", "CI_SWIFT_PRODUCER_REF": "refs/heads/main",
            ].merging(extra) { _, new in new })
        let output = try await runProcessToExit(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/ci-swift-build-inputs.sh"] + arguments,
            environment: environment
        )
        #expect(output.terminationStatus == expectedExitCode)
        let standardOutput = try #require(String(bytes: output.standardOutput, encoding: .utf8))
        if includeDiagnostics {
            return standardOutput + (try #require(String(bytes: output.standardError, encoding: .utf8)))
        }
        return standardOutput
    }

    func inventory(_ name: String, extra: [String: String] = [:]) async throws -> SwiftInputManifest {
        let path = root.appendingPathComponent("\(name).json")
        _ = try await run("inventory", path.path, extra: extra)
        let data = try Data(contentsOf: path)
        let value = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let records = try #require(value["records"] as? [[String: Any]])
        let modificationTimes = Dictionary(
            uniqueKeysWithValues: records.compactMap { record -> (String, Int64)? in
                guard let name = record["path"] as? String,
                    let time = record["mtime_ns"] as? NSNumber
                else { return nil }
                return (name, time.int64Value)
            })
        return SwiftInputManifest(
            path: path, prefix: try #require(value["prefix"] as? String),
            digest: try #require(value["manifest_digest"] as? String),
            modificationTimes: modificationTimes)
    }

    func apply(_ transition: String, seed: SwiftInputManifest) throws {
        switch transition {
        case "content", "collision":
            try "let example = 2".write(to: source, atomically: true, encoding: .utf8)
            if transition == "collision" {
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: source.path)
            }
        case "added-source":
            try "let added = 1".write(
                to: root.appendingPathComponent("Sources/Added.swift"), atomically: true, encoding: .utf8)
        case "resource-added":
            try "new".write(
                to: resource.deletingLastPathComponent().appendingPathComponent("new.txt"), atomically: true,
                encoding: .utf8)
        case "resource-deleted": try FileManager.default.removeItem(at: resource)
        case "resource-renamed":
            try FileManager.default.moveItem(
                at: resource, to: resource.deletingLastPathComponent().appendingPathComponent("renamed.html"))
        case "resource-kind":
            try FileManager.default.removeItem(at: resource)
            try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: true)
        case "resource-mode":
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: resource.path)
        case "source-deleted": try FileManager.default.removeItem(at: source)
        case "source-renamed":
            try FileManager.default.moveItem(
                at: source, to: source.deletingLastPathComponent().appendingPathComponent("Renamed.swift"))
        case "malformed", "duplicate", "path-escape", "scheme":
            var value = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: seed.path)) as? [String: Any])
            if transition == "scheme" {
                value["scheme"] = 2
            } else if transition == "malformed" {
                value["records"] = "invalid"
            } else {
                var records = try #require(value["records"] as? [[String: Any]])
                if transition == "duplicate" { records.append(records[0]) } else { records[0]["path"] = "../escape" }
                value["records"] = records
            }
            try JSONSerialization.data(withJSONObject: value).write(to: seed.path)
        default: break
        }
    }

    func setUnrepresentableSeedTime(_ manifest: URL) async throws {
        let manifestPath = manifest.path
        let python = try await TestToolResolver.resolved().python3
        let exitCode = try await withoutBlockingCooperativePool {
            let process = Process()
            process.executableURL = python
            process.arguments = [
                "-c",
                "import hashlib,json,sys; p=sys.argv[1]; m=json.load(open(p)); "
                    + "next(r for r in m['records'] if r['path']=='Sources/Example.swift')['mtime_ns']=9223372036854775808; "
                    + "m['manifest_digest']=hashlib.sha256(json.dumps(m['records'],sort_keys=True,separators=(',',':'),ensure_ascii=True).encode()).hexdigest(); "
                    + "json.dump(m,open(p,'w'))",
                manifestPath,
            ]
            try TestToolResolver.launch(process)
            process.waitUntilExit()
            TestToolResolver.recordFailedExit(process)
            return process.terminationStatus
        }
        #expect(exitCode == 0)
    }
}
