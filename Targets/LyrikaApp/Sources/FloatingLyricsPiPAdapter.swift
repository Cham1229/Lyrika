import AVKit
import SwiftUI
import UIKit

@MainActor
final class FloatingLyricsPiPAdapter: NSObject, AVPictureInPictureControllerDelegate {
    enum Event {
        case readinessChanged
        case started
        case failed(Error)
        case stopped
    }

    private let receive: (Event) -> Void
    private weak var host: FloatingLyricsPiPSourceView?
    private var style: FloatingLyricsStyle?
    private var controller: AVPictureInPictureController?
    private var readinessObservation: NSKeyValueObservation?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?

    init(receive: @escaping (Event) -> Void) {
        self.receive = receive
    }

    var isReady: Bool { controller?.isPictureInPicturePossible == true }

    func prepare(in host: FloatingLyricsPiPSourceView, content: FloatingLyricsContent) throws {
        let style = content.preferences.style
        if self.host === host, self.style == style, controller != nil { return }

        guard let url = Bundle.main.url(forResource: style.resource, withExtension: "mov") else {
            throw CocoaError(.fileNoSuchFile)
        }

        reset()
        let player = AVQueuePlayer()
        player.isMuted = true
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        host.playerLayer.player = player

        let videoCall = AVPictureInPictureVideoCallViewController()
        videoCall.preferredContentSize = style.size
        videoCall.view.backgroundColor = .black
        let hosting = UIHostingController(rootView: FloatingLyricsView(content: content))
        hosting.view.backgroundColor = .clear
        videoCall.addChild(hosting)
        videoCall.view.addSubview(hosting.view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: videoCall.view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: videoCall.view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: videoCall.view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: videoCall.view.bottomAnchor)
        ])
        hosting.didMove(toParent: videoCall)

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: host, contentViewController: videoCall
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false

        self.host = host
        self.style = style
        self.player = player
        self.looper = looper
        self.controller = controller
        readinessObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.receive(.readinessChanged) }
        }
    }

    func start() -> Bool {
        guard let controller, controller.isPictureInPicturePossible else { return false }
        player?.play()
        controller.startPictureInPicture()
        return true
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    func reset() {
        readinessObservation?.invalidate()
        readinessObservation = nil
        controller?.delegate = nil
        controller?.contentSource = nil
        controller = nil
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player = nil
        host?.playerLayer.player = nil
        host = nil
        style = nil
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        receive(.started)
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller, self.controller === controller else { return }
            player?.pause()
            receive(.failed(error))
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        player?.pause()
        receive(.stopped)
    }
}

struct FloatingLyricsPiPHost: UIViewRepresentable {
    let manager: FloatingLyricsPiPManager

    func makeUIView(context: Context) -> FloatingLyricsPiPSourceView {
        FloatingLyricsPiPSourceView(manager: manager)
    }

    func updateUIView(_ uiView: FloatingLyricsPiPSourceView, context: Context) {}
}

final class FloatingLyricsPiPSourceView: UIView {
    private weak var manager: FloatingLyricsPiPManager?
    private var observesOrientation = false

    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(manager: FloatingLyricsPiPManager) {
        self.manager = manager
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for name in [
            UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
            UIWindow.didBecomeKeyNotification, UIDevice.orientationDidChangeNotification
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !observesOrientation {
            observesOrientation = true
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        } else if window == nil, observesOrientation {
            observesOrientation = false
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
        scheduleEnvironmentUpdate()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scheduleEnvironmentUpdate()
    }

    @objc private func environmentChanged(_ notification: Notification) {
        scheduleEnvironmentUpdate()
    }

    private func scheduleEnvironmentUpdate() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            manager?.hostDidChange(self)
        }
    }
}
