import WebKit

/// Picture in Picture of web video: the YouTube player, two frames down (yt.html on github.io, then YouTube's own
/// frame), or any other `<video>` in the page.
///
/// WebKit has no API that says a web video is in Picture in Picture (`fullscreenState` is element full screen only),
/// so a small script in every frame reports it: it runs in its own content world (`world`), where the frames' own
/// scripts can't see or call its message handler, and it says only two things per frame: a video is in PiP, a video
/// plays. AppLifecycle reads `active` so nothing suspends or pauses web media while the PiP window shows it (#45's
/// black window: media suspended or paused under a PiP window leaves it black, its buttons dead).
///
/// The script also answers `enter()`: the playing video asks WebKit for PiP (`webkitSetPresentationMode`). That is
/// for the self-test, which can't send the app to the Home Screen; a person leaving the app gets WebKit's own
/// automatic PiP.
@MainActor
final class WebPiP: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "FeedMePiP")
    static let handler = "feedmePiP"

    private struct Frame {
        var pip: Bool
        var playing: Bool
        var info: WKFrameInfo
    }
    private var frames: [String: Frame] = [:] // by the script's own id for its frame
    private weak var webView: WKWebView?
    /// When a web video's PiP started or stopped, for the log and AppLifecycle.
    var onChange: ((Bool) -> Void)?

    /// A web video is in Picture in Picture now.
    private(set) var active = false
    /// A web video plays now (in any frame), as the frames last said.
    var playing: Bool { frames.values.contains { $0.playing } }

    func attach(to webView: WKWebView) {
        self.webView = webView
        let uc = webView.configuration.userContentController
        uc.add(self, contentWorld: Self.world, name: Self.handler)
        addScript(to: uc)
    }

    /// The script, added again whenever the user scripts are rebuilt (WebViewController.reloadWithFreshBridge).
    func addScript(to uc: WKUserContentController) {
        uc.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
    }

    /// A new main page: every frame starts again (a video in PiP leaves it as its page goes).
    func reset() {
        frames = [:]
        update()
    }

    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.world == Self.world, let body = message.body as? [String: Any], let id = body["id"] as? String,
              id.count <= 32 else { return }
        if body["gone"] as? Bool == true {
            frames[id] = nil
        } else {
            frames[id] = Frame(pip: body["pip"] as? Bool == true, playing: body["playing"] as? Bool == true, info: message.frameInfo)
        }
        update()
    }

    private func update() {
        let now = frames.values.contains { $0.pip }
        guard now != active else { return }
        active = now
        StreamDoctor.shared.record("pip", now ? "web-start" : "web-stop")
        onChange?(now)
    }

    /// Asks the playing web video (or `mode` "inline": the one in PiP) for that presentation mode. Returns what the
    /// frame said ("pip", "inline", "no-video", "unsupported" or an error).
    func request(_ mode: String) async -> String {
        let want = mode == "inline" ? "inline" : "picture-in-picture"
        let pick = want == "inline" ? frames.values.first { $0.pip } : frames.values.first { $0.playing }
        guard let webView, let f = pick else { return "no-video" }
        let js = "return window.__feedmePiP ? window.__feedmePiP(mode) : 'no-script'"
        do {
            return try await webView.callAsyncJavaScript(js, arguments: ["mode": want], in: f.info, contentWorld: Self.world) as? String ?? "?"
        } catch {
            return "error \(error.localizedDescription)"
        }
    }

    #if DEBUG
    /// SelfTest: frames whose own script says a video plays (not the self-test's stand-in reports, id `selftest`).
    var selfTestFramesPlaying: Int { frames.filter { $0.key != "selftest" && $0.value.playing }.count }
    #endif

    private static let script = """
    (() => {
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.feedmePiP;
      if (!h) return;
      const id = Math.random().toString(36).slice(2, 14);
      const videos = () => [...document.querySelectorAll('video')];
      const inPiP = v => v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === v;
      let last = '';
      const report = () => {
        const vs = videos();
        const pip = vs.some(inPiP), playing = vs.some(v => !v.paused && !v.ended);
        const s = pip + ',' + playing;
        if (s === last) return;
        last = s;
        h.postMessage({ id, pip, playing });
      };
      for (const ev of ['webkitpresentationmodechanged', 'enterpictureinpicture', 'leavepictureinpicture', 'play', 'playing', 'pause', 'ended', 'emptied'])
        document.addEventListener(ev, report, true);
      addEventListener('pagehide', () => { last = ''; h.postMessage({ id, gone: true }); });
      window.__feedmePiP = mode => {
        const vs = videos();
        const v = mode === 'inline' ? vs.find(inPiP) : (vs.find(x => !x.paused && !x.ended) || vs[0]);
        if (!v) return 'no-video';
        if (!v.webkitSupportsPresentationMode || !v.webkitSupportsPresentationMode(mode)) return 'unsupported';
        v.webkitSetPresentationMode(mode);
        return mode === 'inline' ? 'inline' : 'pip';
      };
    })();
    """
}
