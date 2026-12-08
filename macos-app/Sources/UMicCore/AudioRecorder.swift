import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

public struct RecordedAudio: Equatable, Sendable {
    public let url: URL
    public let durationMs: Int
    public let audioBytes: Int
    public let deviceName: String?
    public let metrics: AudioMetrics
}

public enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case invalidInputFormat
    case alreadyRecording
    case notRecording
    case emptyRecording

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone permission denied. Grant access in System Settings → Privacy & Security → Microphone."
        case .invalidInputFormat:
            return "No active microphone input detected. Check your macOS Sound Input settings."
        case .alreadyRecording:
            return "Recording is already in progress."
        case .notRecording:
            return "No active recording to stop."
        case .emptyRecording:
            return "Recording was too short or captured silence."
        }
    }
}

public final class AudioRecorder {
    private var engine: AVAudioEngine?
    private var outputFile: AVAudioFile?
    private var outputURL: URL?
    private var startedAt: Date?
    private var activeDeviceName: String?
    private let writeQueue = DispatchQueue(label: "com.umic.app.audio-write")
    private var isRecordingInternal = false

    public var onLevelUpdate: ((Float) -> Void)?

    public init() {}

    public static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestPermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - CoreAudio Input Device Discovery

    public static func listInputDevices() -> [AudioInputDevice] {
        let defaultID = defaultInputDeviceID()
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        var result: [AudioInputDevice] = []
        for id in deviceIDs {
            guard inputChannelCount(for: id) > 0 else { continue }
            let name = deviceStringProperty(id: id, selector: kAudioObjectPropertyName) ?? "Microphone \(id)"
            let uid = deviceStringProperty(id: id, selector: kAudioDevicePropertyDeviceUID) ?? "\(id)"
            let transport = deviceUInt32Property(id: id, selector: kAudioDevicePropertyTransportType)
            let isVirtual = (transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate)
                || name.lowercased().contains("blackhole")
                || name.lowercased().contains("virtual")
                || name.lowercased().contains("loopback")

            result.append(AudioInputDevice(
                uid: uid,
                name: name,
                deviceID: id,
                isDefault: id == defaultID,
                isVirtual: isVirtual
            ))
        }

        // Physical devices first, default device on top
        return result.sorted { lhs, rhs in
            if lhs.isVirtual != rhs.isVirtual { return !lhs.isVirtual }
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func resolveInputDevice(preferred: String?) -> AudioInputDevice? {
        let devices = listInputDevices()
        if let raw = preferred?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let byUID = devices.first(where: { $0.uid == raw }) {
                return byUID
            }
            if let byName = devices.first(where: { $0.name.caseInsensitiveCompare(raw) == .orderedSame }) {
                return byName
            }
            if let partial = devices.first(where: { $0.name.localizedCaseInsensitiveContains(raw) }) {
                return partial
            }
        }
        return devices.first(where: { $0.isDefault }) ?? devices.first
    }

    // MARK: - Recording Lifecycle

    public func startRecording(preferredDevice: String? = nil) throws {
        guard !isRecordingInternal else {
            throw AudioRecorderError.alreadyRecording
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // Bind requested CoreAudio input device when user explicitly configured one
        let resolvedDevice = Self.resolveInputDevice(preferred: preferredDevice)
        if let preferred = preferredDevice?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           let device = resolvedDevice,
           let audioUnit = inputNode.audioUnit
        {
            var devID = device.deviceID
            AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.invalidInputFormat
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioRecorderError.invalidInputFormat
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.invalidInputFormat
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("umic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let wavURL = tempDir.appendingPathComponent("input.wav")

        let file = try AVAudioFile(
            forWriting: wavURL,
            settings: targetFormat.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        self.outputURL = wavURL
        self.outputFile = file
        self.engine = engine
        self.startedAt = Date()
        self.activeDeviceName = resolvedDevice?.name
        self.isRecordingInternal = true

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            let level = Self.computeNormalizedRMS(buffer: buffer)
            if let callback = self.onLevelUpdate {
                DispatchQueue.main.async {
                    callback(level)
                }
            }

            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let estimatedFrames = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16)
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
                return
            }

            var provided = false
            var convertError: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }

            let status = converter.convert(to: converted, error: &convertError, withInputFrom: inputBlock)
            if status == .error || convertError != nil || converted.frameLength == 0 {
                return
            }

            self.writeQueue.async {
                try? self.outputFile?.write(from: converted)
            }
        }

        engine.prepare()
        try engine.start()
    }

    public func stopRecording(
        trimSilence: Bool = true,
        normalizeAudio: Bool = true
    ) throws -> RecordedAudio {
        guard isRecordingInternal, let url = outputURL else {
            throw AudioRecorderError.notRecording
        }

        let durationMs = Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000)
        let deviceName = activeDeviceName

        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecordingInternal = false

        // Flush pending audio writes and close AVAudioFile so WAV header is finalized
        writeQueue.sync {
            self.outputFile = nil
        }

        outputURL = nil
        startedAt = nil
        activeDeviceName = nil

        let rawAttrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let rawBytes = (rawAttrs?[.size] as? Int) ?? 0
        guard rawBytes > 44 else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw AudioRecorderError.emptyRecording
        }

        let metrics = AudioPreprocessor.process(
            wavURL: url,
            trimSilence: trimSilence,
            normalizeAudio: normalizeAudio,
            deviceName: deviceName
        )

        let finalAttrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let finalBytes = (finalAttrs?[.size] as? Int) ?? rawBytes

        return RecordedAudio(
            url: url,
            durationMs: durationMs,
            audioBytes: finalBytes,
            deviceName: deviceName,
            metrics: metrics
        )
    }

    public func cancelRecording() {
        guard isRecordingInternal else { return }

        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecordingInternal = false

        writeQueue.sync {
            self.outputFile = nil
        }

        if let url = outputURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        outputURL = nil
        startedAt = nil
        activeDeviceName = nil
    }

    // MARK: - Private CoreAudio & Signal Helpers

    private static func defaultInputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawPtr) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func deviceStringProperty(id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }

    private static func deviceUInt32Property(id: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &val)
        return status == noErr ? val : 0
    }

    private static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else {
            return 0
        }
        let samples = channelData[0]
        let count = Int(buffer.frameLength)
        var sumSquares: Float = 0
        for i in 0..<count {
            let s = samples[i]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(count))
        let db = 20 * log10(max(rms, 1e-6))
        let normalized = (db + 50.0) / 42.0
        return min(1.0, max(0.0, normalized))
    }
}
