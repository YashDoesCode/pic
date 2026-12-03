import AppKit
import AVFoundation
import AVKit
import CoreMedia
import Foundation
import PipCore

private struct SendableSampleBuffer: @unchecked Sendable {
    let buffer: CMSampleBuffer
}

@MainActor
protocol PipControllerDelegate: AnyObject {
    func pipDidBecomeActive(_ active: Bool)
    func pipDidRequestPlay(_ playing: Bool)
    func pipDidRequestSeek(delta: Double)
    func pipDidClose()
}

@MainActor
final class PipController: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    weak var delegate: PipControllerDelegate?

    private var hostWindow: NSWindow?
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var possibleObserver: NSKeyValueObservation?
    private var activeObserver: NSKeyValueObservation?

    private let decodeQueue = DispatchQueue(label: "dev.yashdoescode.pip.decode", qos: .userInteractive)
    private var isPlaying = true
    private var currentTime: Double = 0
    private var duration: Double?
    private var wantsPiP = false
    private var lastPts: CMTime = .zero
    private var frameCounter: Int64 = 0

    var isActive: Bool {
        pipController?.isPictureInPictureActive ?? false
    }

    override init() {
        super.init()
        setupHostWindowAndLayer()
    }

    private func setupHostWindowAndLayer() {
        let rect = NSRect(x: -10000, y: -10000, width: 16, height: 9)
        let win = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.alphaValue = 0.01
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .transient]

        let rootView = NSView(frame: NSRect(origin: .zero, size: rect.size))
        rootView.wantsLayer = true
        displayLayer.frame = rootView.bounds
        displayLayer.videoGravity = .resizeAspect
        rootView.layer?.addSublayer(displayLayer)
        win.contentView = rootView
        win.orderFrontRegardless()
        self.hostWindow = win

        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        self.pipController = pip

        possibleObserver = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                guard let self, self.wantsPiP, possible, let pip = self.pipController, !pip.isPictureInPictureActive else {
                    return
                }
                pip.startPictureInPicture()
            }
        }

        activeObserver = pip.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] controller, _ in
            let active = controller.isPictureInPictureActive
            Task { @MainActor [weak self] in
                self?.delegate?.pipDidBecomeActive(active)
            }
        }
    }

    func startSession(paused: Bool, currentTime: Double, duration: Double?) {
        self.isPlaying = !paused
        self.currentTime = currentTime
        self.duration = duration
        self.wantsPiP = true
        self.frameCounter = 0
        self.lastPts = .zero
        displayLayer.sampleBufferRenderer.flush()
        pipController?.invalidatePlaybackState()

        if let pip = pipController, pip.isPictureInPicturePossible, !pip.isPictureInPictureActive {
            pip.startPictureInPicture()
        }
    }

    func updatePlaybackState(paused: Bool?, currentTime: Double?, duration: Double?) {
        if let paused { self.isPlaying = !paused }
        if let currentTime { self.currentTime = currentTime }
        if let duration { self.duration = duration }
        pipController?.invalidatePlaybackState()
    }

    func enqueueJPEGFrame(_ jpegData: Data) {
        frameCounter += 1
        let idx = frameCounter
        let pts = CMTime(value: idx, timescale: 30)

        decodeQueue.async { [weak self] in
            guard let sb = try? SampleBufferConverter.makeSampleBuffer(fromJPEG: jpegData, pts: pts) else {
                return
            }
            let box = SendableSampleBuffer(buffer: sb)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let renderer = self.displayLayer.sampleBufferRenderer
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(box.buffer)
                }
                if self.wantsPiP, let pip = self.pipController, pip.isPictureInPicturePossible, !pip.isPictureInPictureActive {
                    pip.startPictureInPicture()
                }
            }
        }
    }

    func stop() {
        wantsPiP = false
        if let pip = pipController, pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        }
        displayLayer.sampleBufferRenderer.flush()
    }

    // MARK: - AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.delegate?.pipDidBecomeActive(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.wantsPiP = false
            self.displayLayer.sampleBufferRenderer.flush()
            self.delegate?.pipDidBecomeActive(false)
            self.delegate?.pipDidClose()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        NSLog("[PipController] Failed to start PiP: %@", String(describing: error))
        Task { @MainActor [weak self] in
            self?.wantsPiP = false
            self?.delegate?.pipDidBecomeActive(false)
            self?.delegate?.pipDidClose()
        }
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlaying = playing
            self?.delegate?.pipDidRequestPlay(playing)
            self?.pipController?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            if let duration, duration.isFinite, duration > 0 {
                return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
            }
            return CMTimeRange(start: .zero, duration: .positiveInfinity)
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated {
            !self.isPlaying
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // AVKit automatically adjusts PiP window aspect ratio.
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        let seconds = CMTimeGetSeconds(skipInterval)
        Task { @MainActor [weak self] in
            self?.delegate?.pipDidRequestSeek(delta: seconds)
        }
        completionHandler()
    }
}
