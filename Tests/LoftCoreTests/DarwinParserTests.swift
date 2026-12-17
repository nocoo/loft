import Darwin
import Foundation
import XCTest
@testable import LoftCore

final class DarwinParserTests: XCTestCase {
    func testKernProcargs2StrictBoundsNeverLeakEnviron() {
        // [argc=2][exec_path\0\0\0][arg0\0][arg1\0][ENV=secret\0]
        var bytes = Data()
        var argc: Int32 = 2
        withUnsafeBytes(of: &argc) { bytes.append(contentsOf: $0) }
        bytes.append(Data("/usr/local/bin/bun\0\0\0".utf8))
        bytes.append(Data("bun\0".utf8))
        bytes.append(Data("run\0".utf8))
        bytes.append(Data("API_SECRET=should_not_appear\0".utf8))

        let parsed = DarwinProcessScanner.parseKernProcargs2(bytes)
        XCTAssertEqual(parsed, ["bun", "run"])
    }

    func testKernProcargs2TruncatedOrZeroArgc() {
        XCTAssertEqual(DarwinProcessScanner.parseKernProcargs2(Data([1, 2])), [])
        var zeroArgc: Int32 = 0
        var data = Data()
        withUnsafeBytes(of: &zeroArgc) { data.append(contentsOf: $0) }
        data.append(Data("/bin/zsh\0".utf8))
        XCTAssertEqual(DarwinProcessScanner.parseKernProcargs2(data), [])
    }

    func testCpuPercentComputationAndJumpReset() {
        let base = MachTimebase(numer: 125, denom: 3) // 41.666ns per tick (typical Apple Silicon)
        let first = DarwinProcessScanner.computeCPUPercent(
            previousTicks: nil,
            currentTicks: 24_000_000,
            previousMonoNs: nil,
            currentMonoNs: 2_000_000_000,
            timebase: base
        )
        XCTAssertNil(first)

        // Delta ticks = 24_000_000 * 125 / 3 = 1_000_000_000 ns (1.0s CPU in 2.0s wall = 50%)
        let second = DarwinProcessScanner.computeCPUPercent(
            previousTicks: 24_000_000,
            currentTicks: 48_000_000,
            previousMonoNs: 2_000_000_000,
            currentMonoNs: 4_000_000_000,
            timebase: base
        )
        XCTAssertNotNil(second)
        XCTAssertEqual(second ?? 0, 50.0, accuracy: 0.1)

        // Jump > 20s or backwards resets to nil
        let jump = DarwinProcessScanner.computeCPUPercent(
            previousTicks: 48_000_000,
            currentTicks: 50_000_000,
            previousMonoNs: 4_000_000_000,
            currentMonoNs: 40_000_000_000,
            timebase: base,
            maxGapNs: 20_000_000_000
        )
        XCTAssertNil(jump)
    }

    func testParseLaunchctlListAndPrintProperties() {
        let listOut = """
        PID\tStatus\tLabel
        -\t0\tcom.apple.Safari
        6263\t0\tio.github.nocoli-microsoft.teams-cli
        7534\t0\tapplication.com.google.antigravity.123
        9999\t0\tcom.nocoo.demo
        """
        let jobs = LaunchdInspector.parseLaunchctlList(listOut)
        XCTAssertEqual(jobs[6263]?.label, "io.github.nocoli-microsoft.teams-cli")
        XCTAssertEqual(jobs[7534]?.isApplicationGUI, true)
        XCTAssertEqual(jobs[9999]?.isApplicationGUI, false)

        let printOut = """
        gui/501/io.github.nocoli-microsoft.teams-cli = {
        \tactive count = 1
        \tproperties = keepalive | runatload
        }
        """
        let props = LaunchdInspector.parseLaunchctlPrintProperties(printOut)
        XCTAssertTrue(props.hasKeepAlive)
        XCTAssertTrue(props.hasRunAtLoad)
    }

    func testPlistKeepAliveDictionaryDetected() throws {
        let dictPlist: [String: Any] = [
            "Label": "com.test.job",
            "ProgramArguments": ["/bin/zsh", "-c", "node app.js"],
            "KeepAlive": ["SuccessfulExit": false],
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dictPlist, format: .xml, options: 0)
        let parsed = LaunchdInspector.parsePlistData(data, path: "/tmp/com.test.job.plist")
        XCTAssertEqual(parsed?.label, "com.test.job")
        XCTAssertEqual(parsed?.hasKeepAlive, true)
        XCTAssertEqual(parsed?.hasRunAtLoad, true)
    }

    func testIPv4AndIPv6SocketDeduplication() {
        let sockets = DarwinProcessScanner.mergeSockets([
            .init(port: 7023, address: "::", isIPv4: false, isIPv6: true),
            .init(port: 7023, address: "127.0.0.1", isIPv4: true, isIPv6: false)
        ])
        XCTAssertEqual(sockets.count, 1)
        XCTAssertEqual(sockets.first?.addresses, ["127.0.0.1", "::"])
        XCTAssertEqual(sockets.first?.isLoopbackOnly, false)
        XCTAssertEqual(sockets.first?.isIPv4, true)
        XCTAssertEqual(sockets.first?.isIPv6, true)
    }

    func testDarwinScannerReadOnlySelfScan() {
        let scanner = DarwinProcessScanner()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let result = scanner.scan(includeDetailsForNonListeners: [selfPID])
        XCTAssertFalse(result.processes.isEmpty)
        let selfProc = result.processes.first { $0.pid == selfPID }
        XCTAssertNotNil(selfProc)
        XCTAssertNotNil(selfProc?.executablePath)
    }
}
