import XCTest
import CoreAudio
@testable import BusyLight

@MainActor
final class MicrophoneMonitorTests: XCTestCase {

    func testInitialState() {
        let monitor = MicrophoneMonitor.shared
        _ = monitor.isMicrophoneOn
    }

    func testNotificationPosted() {
        let expectation = XCTestExpectation(description: "Mic state change notification")
        expectation.isInverted = true

        let observer = NotificationCenter.default.addObserver(
            forName: .microphoneStateChanged,
            object: nil,
            queue: .main
        ) { _ in
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 0.5)
        NotificationCenter.default.removeObserver(observer)
    }

    func testStartStopMonitoring() {
        let monitor = MicrophoneMonitor.shared
        monitor.startMonitoring()
        monitor.startMonitoring() // No-op
        monitor.stopMonitoring()
        monitor.stopMonitoring() // Safe
    }

    func testRunningSomewhereListenerAddressUsesGlobalScope() {
        let address = MicrophoneMonitor.runningSomewhereListenerAddress()

        XCTAssertEqual(address.mSelector, kAudioDevicePropertyDeviceIsRunningSomewhere)
        XCTAssertEqual(address.mScope, kAudioObjectPropertyScopeGlobal)
        XCTAssertEqual(address.mElement, kAudioObjectPropertyElementMain)
    }

    func testOutputOnlyProcessOnInputDeviceDoesNotCountAsMicRunning() {
        let state = MicrophoneMonitor.ProcessAudioState(
            isRunningInput: false,
            inputDevices: [101],
            knownInputDevices: [101]
        )

        XCTAssertFalse(MicrophoneMonitor.isProcessUsingMicrophone(state))
    }

    func testInputRunningProcessOnInputDeviceCountsAsMicRunning() {
        let state = MicrophoneMonitor.ProcessAudioState(
            isRunningInput: true,
            inputDevices: [101],
            knownInputDevices: [101]
        )

        XCTAssertTrue(MicrophoneMonitor.isProcessUsingMicrophone(state))
    }
}
