// system-audio-capture — record what the Mac is playing (system audio) as
// 16 kHz mono s16le PCM, using a Core Audio process tap (macOS 14.4+).
// No virtual driver and no change to the user's output device.
//
//   system-audio-capture <out.pcm | ->
//
// Appends PCM to the file (or stdout with "-") until SIGINT/SIGTERM.
// Status lines go to stderr.
//
// Permission: macOS asks for "System Audio Recording" on behalf of the
// *responsible* process. When launched by Hammerspoon that would be
// Hammerspoon, whose Info.plist lacks NSAudioCaptureUsageDescription, so we
// re-spawn ourselves with responsibility disclaimed; TCC then uses this
// binary's embedded Info.plist (see tools/system-audio-capture.plist).
//
// Build:
//   swiftc -O tools/system-audio-capture.swift -o system-audio-capture \
//     -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
//     -Xlinker tools/system-audio-capture.plist

import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

let TARGET_RATE = 16000.0

func fail(_ msg: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(("system-audio-capture: " + msg + "\n").data(using: .utf8)!)
    exit(code)
}

func note(_ msg: String) {
    FileHandle.standardError.write(("system-audio-capture: " + msg + "\n").data(using: .utf8)!)
}

guard CommandLine.arguments.count == 2 else {
    fail("usage: system-audio-capture <out.pcm | ->", 64)
}

// ---------------------------------------------------------------------------
// Responsibility disclaim: re-spawn as our own responsible process
// ---------------------------------------------------------------------------

typealias DisclaimFn = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

if ProcessInfo.processInfo.environment["LW_SAC_CHILD"] == nil {
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    if let sym = dlsym(rtldDefault, "responsibility_spawnattrs_setdisclaim"),
       let exe = Bundle.main.executablePath {
        let disclaim = unsafeBitCast(sym, to: DisclaimFn.self)
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        _ = disclaim(&attr, 1)
        var env = ProcessInfo.processInfo.environment
        env["LW_SAC_CHILD"] = "1"
        let argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, nil, &attr, argv, envp)
        posix_spawnattr_destroy(&attr)
        if rc == 0 {
            // Forward stop signals to the child and mirror its exit status
            for sig in [SIGINT, SIGTERM] {
                signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
                src.setEventHandler { kill(pid, sig) }
                src.resume()
                _ = Unmanaged.passRetained(src as AnyObject)
            }
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
                exit(code)
            }
            dispatchMain()
        }
        note("disclaimed spawn failed (\(rc)); capturing in-process")
    }
}

// ---------------------------------------------------------------------------
// Core Audio helpers
// ---------------------------------------------------------------------------

func check(_ status: OSStatus, _ what: String) {
    if status != noErr { fail("\(what) failed (OSStatus \(status))") }
}

func defaultOutputUID() -> String {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev),
          "read default output device")
    addr.mSelector = kAudioDevicePropertyDeviceUID
    var uid: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    check(AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &uid), "read output device UID")
    return uid!.takeRetainedValue() as String
}

// ---------------------------------------------------------------------------
// Tap + private aggregate device
// ---------------------------------------------------------------------------

let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
tapDesc.uuid = UUID()
tapDesc.name = "local-whisper system audio"
tapDesc.isPrivate = true
tapDesc.muteBehavior = .unmuted

var tapID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateProcessTap(tapDesc, &tapID), "create process tap")

var fmtAddr = AudioObjectPropertyAddress(
    mSelector: kAudioTapPropertyFormat,
    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var tapASBD = AudioStreamBasicDescription()
var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
check(AudioObjectGetPropertyData(tapID, &fmtAddr, 0, nil, &asbdSize, &tapASBD), "read tap format")

let outputUID = defaultOutputUID()
let aggDesc: [String: Any] = [
    kAudioAggregateDeviceNameKey: "local-whisper system audio",
    kAudioAggregateDeviceUIDKey: "com.local-whisper.sac." + UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: outputUID,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
    kAudioAggregateDeviceTapListKey: [[
        kAudioSubTapDriftCompensationKey: true,
        kAudioSubTapUIDKey: tapDesc.uuid.uuidString,
    ]],
]
var aggID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID), "create aggregate device")

guard let srcFormat = AVAudioFormat(streamDescription: &tapASBD),
      let dstFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: TARGET_RATE,
                                    channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else {
    fail("unsupported tap format \(tapASBD.mSampleRate) Hz / \(tapASBD.mChannelsPerFrame) ch")
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

let outPath = CommandLine.arguments[1]
let out: FileHandle
if outPath == "-" {
    out = FileHandle.standardOutput
} else {
    if !FileManager.default.fileExists(atPath: outPath) {
        FileManager.default.createFile(atPath: outPath, contents: nil,
                                       attributes: [.posixPermissions: 0o600])
    }
    guard let h = FileHandle(forWritingAtPath: outPath) else { fail("cannot open \(outPath)") }
    h.seekToEndOfFile()
    out = h
}

// ---------------------------------------------------------------------------
// IO proc: tap buffers → 16 kHz mono s16le
// ---------------------------------------------------------------------------

let ioQueue = DispatchQueue(label: "local-whisper.sac.io", qos: .userInitiated)
var peak: Float = 0          // max |sample| since last status line (for diagnostics)
var framesOut: Int = 0       // frames written so far (all access on ioQueue)

// Wall-clock alignment. The tap delivers nothing until some app plays audio,
// and the device may idle again during long silences; the transcription
// engine assumes the file runs in real time from launch. So fill any gap
// with silence: the file length always tracks elapsed time.
let startNs = DispatchTime.now().uptimeNanoseconds
let GAP_FRAMES = Int(0.25 * TARGET_RATE)
func expectedFrames() -> Int {
    Int(Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1e9 * TARGET_RATE)
}
func padTo(_ target: Int) {
    let missing = target - framesOut
    if missing <= 0 { return }
    out.write(Data(count: missing * 2))
    framesOut += missing
}

var procID: AudioDeviceIOProcID?
check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, ioQueue) { _, inInput, _, _, _ in
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, bufferListNoCopy: inInput, deallocator: nil),
          inBuf.frameLength > 0 else { return }
    if let ch = inBuf.floatChannelData {
        let n = Int(inBuf.frameLength) * (srcFormat.isInterleaved ? Int(srcFormat.channelCount) : 1)
        for i in 0..<n { peak = max(peak, abs(ch[0][i])) }
    }
    let capacity = AVAudioFrameCount(Double(inBuf.frameLength) * TARGET_RATE / srcFormat.sampleRate) + 64
    guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: capacity) else { return }
    var fed = false
    var err: NSError?
    converter.convert(to: outBuf, error: &err) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return inBuf
    }
    if err != nil || outBuf.frameLength == 0 { return }
    // This buffer ends "now": pad first if the stream was idle
    let bufferStart = expectedFrames() - Int(outBuf.frameLength)
    if bufferStart - framesOut > GAP_FRAMES { padTo(bufferStart) }
    let bytes = Int(outBuf.frameLength) * 2
    out.write(Data(bytes: outBuf.int16ChannelData![0], count: bytes))
    framesOut += Int(outBuf.frameLength)
}, "create IO proc")

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

func teardown() {
    if let p = procID {
        AudioDeviceStop(aggID, p)
        AudioDeviceDestroyIOProcID(aggID, p)
    }
    AudioHardwareDestroyAggregateDevice(aggID)
    AudioHardwareDestroyProcessTap(tapID)
    try? out.synchronize()
}

for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        teardown()
        note("stopped (\(String(format: "%.1f", Double(framesOut) / TARGET_RATE)) s captured)")
        exit(0)
    }
    src.resume()
    _ = Unmanaged.passRetained(src as AnyObject)
}

check(AudioDeviceStart(aggID, procID), "start capture")

// Keep writing silence while no audio is delivered (lags real time by
// GAP_FRAMES so a late-arriving buffer still lands in the right place)
let padTimer = DispatchSource.makeTimerSource(queue: ioQueue)
padTimer.schedule(deadline: .now() + 0.1, repeating: 0.1)
padTimer.setEventHandler {
    let target = expectedFrames() - GAP_FRAMES
    if target - framesOut > GAP_FRAMES { padTo(target) }
}
padTimer.resume()
note("capturing system audio: tap \(Int(tapASBD.mSampleRate)) Hz \(tapASBD.mChannelsPerFrame) ch → 16 kHz mono s16le")

// Diagnostics once a second (stderr): seconds written and peak level.
// A peak stuck at 0 while something is playing means the permission was denied.
if ProcessInfo.processInfo.environment["LW_SAC_VERBOSE"] != nil {
    let timer = DispatchSource.makeTimerSource(queue: ioQueue)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler {
        let db = peak > 0 ? 20 * log10(peak) : -120
        note(String(format: "%.1f s, peak %.0f dBFS", Double(framesOut) / TARGET_RATE, db))
        peak = 0
    }
    timer.resume()
    _ = Unmanaged.passRetained(timer as AnyObject)
}

dispatchMain()
