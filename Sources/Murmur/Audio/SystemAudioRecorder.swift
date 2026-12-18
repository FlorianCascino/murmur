import AVFoundation
import AudioToolbox
import CoreAudio

/// Captures everything the Mac plays (the other side of a Teams/Zoom call) with a
/// Core Audio process tap (macOS 14.2+). macOS asks for "System Audio Recording"
/// permission the first time.
final class SystemAudioRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let ioQueue = DispatchQueue(label: "murmur.systemaudio.io", qos: .userInitiated)
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onFirstBuffer: ((Date) -> Void)?
    private var sawFirst = false

    func start(writingTo url: URL) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Murmur system audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(description, &tap)
        guard err == noErr else { throw RecorderError.osStatus("Creating the system audio tap", err) }
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        err = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &size, &asbd)
        guard err == noErr else { stop(); throw RecorderError.osStatus("Reading the system audio format", err) }
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            stop(); throw RecorderError.message("Could not determine the system audio format.")
        }

        let outputUID = try Self.defaultOutputDeviceUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Murmur capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg)
        guard err == noErr else { stop(); throw RecorderError.osStatus("Creating the capture device", err) }
        aggregateID = agg

        let outFile = try AVAudioFile(forWriting: url, settings: format.settings,
                                      commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
        file = outFile
        sawFirst = false

        err = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            guard let self,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil),
                  buffer.frameLength > 0
            else { return }
            if !self.sawFirst { self.sawFirst = true; self.onFirstBuffer?(Date()) }
            try? self.file?.write(from: buffer)
            // The buffer memory is only valid during this callback, so hand on a copy.
            if let onBuffer = self.onBuffer, let copy = buffer.copy() as? AVAudioPCMBuffer {
                onBuffer(copy)
            }
        }
        guard err == noErr else { stop(); throw RecorderError.osStatus("Starting system audio", err) }
        err = AudioDeviceStart(aggregateID, ioProcID)
        guard err == noErr else { stop(); throw RecorderError.osStatus("Starting system audio", err) }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        ioQueue.sync { file = nil }
    }

    private static func defaultOutputDeviceUID() throws -> String {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard err == noErr else { throw RecorderError.osStatus("Finding the output device", err) }

        var uid: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        err = withUnsafeMutablePointer(to: &uid) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard err == noErr else { throw RecorderError.osStatus("Reading the output device", err) }
        return uid as String
    }
}
