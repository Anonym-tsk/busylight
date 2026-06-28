import Foundation
import CoreAudio

extension Notification.Name {
    static let microphoneStateChanged = Notification.Name("BusyLight.microphoneStateChanged")
}

@MainActor
@Observable
final class MicrophoneMonitor {
    static let shared = MicrophoneMonitor()

    struct ProcessAudioState {
        let isRunningInput: Bool
        let inputDevices: [AudioDeviceID]
        let knownInputDevices: Set<AudioDeviceID>
    }

    private(set) var isMicrophoneOn = false
    private var isMonitoring = false

    /// Blocks registered per device for input-running changes, keyed by device ID.
    private var deviceListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]

    /// Block registered for system device-list changes.
    private var deviceListBlock: AudioObjectPropertyListenerBlock?

    static func runningSomewhereListenerAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func isProcessUsingMicrophone(_ state: ProcessAudioState) -> Bool {
        guard state.isRunningInput else { return false }
        guard !state.inputDevices.isEmpty else { return true }
        return !state.knownInputDevices.isDisjoint(with: state.inputDevices)
    }

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        registerDeviceListListener()
        registerPerDeviceListeners()
        checkMicState()
    }

    func stopMonitoring() {
        removeAllListeners()
        isMonitoring = false
    }

    // MARK: - Listeners

    private func registerDeviceListListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleDeviceListChanged()
            }
        }
        deviceListBlock = block

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }

    private func handleDeviceListChanged() {
        removePerDeviceListeners()
        registerPerDeviceListeners()
        checkMicState()
    }

    private func registerPerDeviceListeners() {
        let devices = enumerateInputDevices()

        for device in devices {
            var runningAddress = Self.runningSomewhereListenerAddress()

            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in
                    self?.checkMicState()
                }
            }
            deviceListenerBlocks[device] = block

            AudioObjectAddPropertyListenerBlock(
                device, &runningAddress, DispatchQueue.main, block
            )
        }
    }

    private func removePerDeviceListeners() {
        for (device, block) in deviceListenerBlocks {
            var runningAddress = Self.runningSomewhereListenerAddress()
            AudioObjectRemovePropertyListenerBlock(
                device, &runningAddress, DispatchQueue.main, block
            )
        }
        deviceListenerBlocks.removeAll()
    }

    private func removeAllListeners() {
        removePerDeviceListeners()

        if let block = deviceListBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address, DispatchQueue.main, block
            )
            deviceListBlock = nil
        }
    }

    // MARK: - State Check

    private func checkMicState() {
        let isRunning = isAnyMicRunning()
        guard isMicrophoneOn != isRunning else { return }

        isMicrophoneOn = isRunning
        NotificationCenter.default.post(
            name: .microphoneStateChanged,
            object: nil,
            userInfo: ["isOn": isMicrophoneOn]
        )
    }

    private func isAnyMicRunning() -> Bool {
        let inputDevices = Set(enumerateInputDevices())
        guard !inputDevices.isEmpty else { return false }

        for process in enumerateAudioProcesses() {
            let state = ProcessAudioState(
                isRunningInput: readUInt32Property(
                    objectID: process,
                    selector: kAudioProcessPropertyIsRunningInput
                ) == 1,
                inputDevices: readObjectList(
                    objectID: process,
                    selector: kAudioProcessPropertyDevices,
                    scope: kAudioObjectPropertyScopeInput
                ),
                knownInputDevices: inputDevices
            )

            if Self.isProcessUsingMicrophone(state) {
                return true
            }
        }
        return false
    }

    // MARK: - Device Enumeration

    /// Returns all audio devices that have at least one input stream.
    private func enumerateInputDevices() -> [AudioDeviceID] {
        var propertySize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &propertySize
        )
        guard status == noErr, propertySize > 0 else { return [] }

        let deviceCount = Int(propertySize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &propertySize, &devices
        )
        guard status == noErr else { return [] }

        // Filter to devices with input streams
        return devices.filter { device in
            var inputStreamSize: UInt32 = 0
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            let s = AudioObjectGetPropertyDataSize(device, &inputAddress, 0, nil, &inputStreamSize)
            return s == noErr && inputStreamSize > 0
        }
    }

    private func enumerateAudioProcesses() -> [AudioObjectID] {
        readObjectList(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList
        )
    }

    private func readUInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value
    }

    private func readObjectList(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var propertySize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var status = AudioObjectGetPropertyDataSize(
            objectID,
            &address, 0, nil, &propertySize
        )
        guard status == noErr, propertySize > 0 else { return [] }

        let objectCount = Int(propertySize) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: objectCount)
        status = AudioObjectGetPropertyData(
            objectID, &address, 0, nil, &propertySize, &objects
        )
        guard status == noErr else { return [] }

        return objects
    }
}
