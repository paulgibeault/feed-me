import AVKit
import UIKit

/// The native video player for direct video feeds (the bridge's `audio.video`): AVKit over AudioEngine's shared
/// AVPlayer, with AVKit's own Picture in Picture. (Web video has no PiP: WebViewController's configuration, #45.)
@MainActor
final class NativeVideo: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
    /// Presents the player (the page's host).
    weak var presenter: UIViewController?
    private weak var videoController: AVPlayerViewController?
    private var pipController: AVPlayerViewController? // retained only while Picture in Picture is active
    private(set) var pipActive = false

    override init() {
        super.init()
        AudioEngine.shared.onPlayerReplaced = { [weak self] p in // a media-services reset made a new player
            guard let self else { return }
            if let vc = self.videoController, vc.player != nil { vc.player = p }
            if let vc = self.pipController, vc.player != nil { vc.player = p }
        }
    }

    private func present(_ vc: UIViewController, completion: (() -> Void)? = nil) {
        guard let p = presenter else { return }
        (p.presentedViewController ?? p).present(vc, animated: true, completion: completion)
    }

    func present(play: Bool) {
        let audio = AudioEngine.shared
        guard audio.currentKey != nil else { return }
        if play { audio.play() }
        if let vc = videoController, vc.presentingViewController != nil {
            if vc.player == nil { vc.player = audio.avPlayer }
            return
        }
        let vc = AVPlayerViewController()
        vc.player = audio.avPlayer
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = false // AudioEngine owns Lock Screen metadata and ±15/30 s controls
        vc.delegate = self
        videoController = vc
        present(vc)
    }

    /// The episode is unloaded: the player closes.
    func dismiss() {
        if let vc = videoController { vc.player = nil; vc.dismiss(animated: true) }
    }

    /// Locking or leaving the app: detach the video surface (unless PiP is active) so AVPlayer keeps playing audio
    /// natively in the background.
    func detachForBackground() {
        if let vc = videoController, !pipActive { vc.player = nil }
    }

    /// Returning from the lock screen: reattach the video surface at the exact current second with no reload.
    func reattach() {
        if let vc = videoController, vc.player == nil { vc.player = AudioEngine.shared.avPlayer }
    }

    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) {
        pipActive = true
        pipController = vc
    }

    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
        pipActive = false
        pipController = nil
    }

    func playerViewController(_ vc: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        if vc.presentingViewController == nil {
            videoController = vc
            present(vc) { done(true) }
        } else {
            done(true)
        }
    }
}
