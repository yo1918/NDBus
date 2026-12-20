import AVFoundation
import CoreAudio
import CoreGraphics
import dnssd
import Foundation
import Network
import NDBusCore

/// Live macOS privacy permission status rendered inside the Setup Guide.
enum PermissionStatus: Equatable, Sendable {
    case granted
    case denied
    case notDetermined
    case needsVerification
    case checking
}

/// Snapshot of all macOS privacy permissions relevant to NDBus setup.
struct SetupPermissionsSnapshot: Equatable, Sendable {
    var localNetwork: PermissionStatus = .checking
    var microphone: PermissionStatus = .notDetermined
    var systemAudioCapture: PermissionStatus = .notDetermined
}

/// Testable abstraction over live macOS permission APIs (AVFoundation, Network, CoreAudio Process Tap).
protocol PermissionChecking: Sendable {
    func checkMicrophone() -> PermissionStatus
    func requestMicrophone() async -> PermissionStatus
    func checkLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus
    func requestLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus
    func checkSystemAudioCapture(hasActiveTapStream: Bool, hasTapError: Bool) -> PermissionStatus
    func requestSystemAudioCapture(hasActiveTapStream: Bool) async -> PermissionStatus
}

/// Live macOS permission checker following Apple TN3179 (Local Network), AVFoundation (Mic),
/// and CoreAudio Process Tap (System Audio Recording).
final class LivePermissionChecker: PermissionChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var hasRequestedSystemAudioTap = false

    func checkMicrophone() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    func requestMicrophone() async -> PermissionStatus {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        return granted ? .granted : .denied
    }

    func checkLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus {
        if hasActivePeer { return .granted }
        return await probeLocalNetwork(timeoutSeconds: 2.5)
    }

    func requestLocalNetwork(hasActivePeer: Bool) async -> PermissionStatus {
        if hasActivePeer { return .granted }
        return await probeLocalNetwork(timeoutSeconds: 2.5)
    }

    func checkSystemAudioCapture(hasActiveTapStream: Bool, hasTapError: Bool) -> PermissionStatus {
        if hasActiveTapStream { return .granted }
        if hasTapError { return .denied }
        if CGPreflightScreenCaptureAccess() { return .granted }
        let requested = lock.withLock { hasRequestedSystemAudioTap }
        return requested ? .needsVerification : .notDetermined
    }

    func requestSystemAudioCapture(hasActiveTapStream: Bool) async -> PermissionStatus {
        if hasActiveTapStream { return .granted }
        guard #available(macOS 14.2, *) else {
            return .needsVerification
        }
        lock.withLock { hasRequestedSystemAudioTap = true }

        return await Task.detached(priority: .userInitiated) {
            var excluded: [AudioObjectID] = []
            if let selfObject = Self.currentProcessAudioObject() {
                excluded.append(selfObject)
            }
            let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
            desc.name = "NDBus Permission Probe"
            desc.isPrivate = true
            desc.muteBehavior = .unmuted

            var tapID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(desc, &tapID)
            if status == noErr {
                if tapID != kAudioObjectUnknown {
                    _ = AudioHardwareDestroyProcessTap(tapID)
                }
                return CGPreflightScreenCaptureAccess() ? .granted : .needsVerification
            }
            return .denied
        }.value
    }

    // MARK: Helpers

    private static func currentProcessAudioObject() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &object
        )
        return (status == noErr && object != kAudioObjectUnknown) ? object : nil
    }

    /// Apple TN3179 Bonjour browser probe with a one-shot continuation guard and guaranteed cleanup.
    private func probeLocalNetwork(timeoutSeconds: TimeInterval) async -> PermissionStatus {
        final class OneShotProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<PermissionStatus, Never>?
            private var browser: NWBrowser?
            private var timeout: DispatchWorkItem?
            private var completed = false

            func start(
                continuation: CheckedContinuation<PermissionStatus, Never>,
                timeoutSeconds: TimeInterval
            ) {
                let queue = DispatchQueue(label: "com.ndbus.permission.local-network")
                let params = NWParameters.tcp
                params.includePeerToPeer = true
                let descriptor = NWBrowser.Descriptor.bonjour(type: NDBusNetwork.bonjourServiceType, domain: "local")
                let browser = NWBrowser(for: descriptor, using: params)

                let work = DispatchWorkItem { [weak self] in
                    self?.finish(with: .notDetermined)
                }

                lock.withLock {
                    self.continuation = continuation
                    self.browser = browser
                    self.timeout = work
                }

                browser.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        self?.finish(with: .granted)
                    case .waiting(let error), .failed(let error):
                        if case .dns(let code) = error, Int(code) == Int(kDNSServiceErr_PolicyDenied) {
                            self?.finish(with: .denied)
                        }
                    case .cancelled:
                        self?.finish(with: .notDetermined)
                    default:
                        break
                    }
                }

                browser.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
            }

            private func finish(with status: PermissionStatus) {
                let (cont, activeBrowser, activeWork): (CheckedContinuation<PermissionStatus, Never>?, NWBrowser?, DispatchWorkItem?) = lock.withLock {
                    guard !completed else { return (nil, nil, nil) }
                    completed = true
                    let c = continuation
                    let b = browser
                    let w = timeout
                    continuation = nil
                    browser = nil
                    timeout = nil
                    return (c, b, w)
                }
                activeWork?.cancel()
                activeBrowser?.stateUpdateHandler = nil
                activeBrowser?.cancel()
                cont?.resume(returning: status)
            }
        }

        return await withCheckedContinuation { continuation in
            OneShotProbe().start(continuation: continuation, timeoutSeconds: timeoutSeconds)
        }
    }
}
