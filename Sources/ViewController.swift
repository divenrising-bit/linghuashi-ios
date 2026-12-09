import UIKit
import WebKit

/// 安卓 MainActivity 的 iOS 对应物：本地资源服务 + WKWebView + 注入加速引擎。
final class ViewController: UIViewController {

    private var webView: WKWebView!
    private var splash: UIView!
    private var splashTitle: UILabel!
    private var splashStatus: UILabel!
    private var splashBar: UIProgressView!
    private var reloadButton: UIButton!

    private var didLoadGame = false

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 1)

        buildWebView()
        buildSplash()

        UIApplication.shared.isIdleTimerDisabled = true

        LocalServer.shared.gameRoots = roots()
        do {
            try LocalServer.shared.start()
        } catch {
            showSplashError("本地服务启动失败：\(error.localizedDescription)")
            return
        }

        bootstrap()
    }

    override var prefersStatusBarHidden: Bool { true }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    // MARK: - 资源目录

    private func roots() -> [URL] {
        var list: [URL] = []
        // 更新下来的资源优先
        list.append(Updater.shared.gameDir)
        // 如果以后想把资源打进包里，放到 LingHuaShi/Resources/game 就会自动生效
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("game", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.path) {
            list.append(bundled)
        }
        return list
    }

    // MARK: - UI

    private func buildWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.suppressesIncrementalRendering = false
        if #available(iOS 14.0, *) {
            config.defaultWebpagePreferences.allowsContentJavaScript = true
        }

        let controller = WKUserContentController()
        controller.add(self, name: "lhsStatus")
        controller.add(self, name: "lhsCmd")
        for script in injectedScripts() {
            controller.addUserScript(script)
        }
        config.userContentController = controller

        let frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.bounds.height)
        webView = WKWebView(frame: frame, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.isScrollEnabled = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.navigationDelegate = self
        webView.uiDelegate = self
        view.addSubview(webView)
    }

    private func buildSplash() {
        splash = UIView(frame: view.bounds)
        splash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        splash.backgroundColor = UIColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 1)
        view.addSubview(splash)

        splashTitle = UILabel()
        splashTitle.text = "灵画师"
        splashTitle.textColor = UIColor(red: 0.89, green: 0.79, blue: 0.56, alpha: 1)
        splashTitle.font = UIFont.systemFont(ofSize: 30, weight: .semibold)
        splashTitle.textAlignment = .center
        splashTitle.translatesAutoresizingMaskIntoConstraints = false
        splash.addSubview(splashTitle)

        splashStatus = UILabel()
        splashStatus.text = "正在检查游戏更新…"
        splashStatus.textColor = UIColor(white: 0.78, alpha: 1)
        splashStatus.font = UIFont.systemFont(ofSize: 15)
        splashStatus.textAlignment = .center
        splashStatus.numberOfLines = 0
        splashStatus.translatesAutoresizingMaskIntoConstraints = false
        splash.addSubview(splashStatus)

        splashBar = UIProgressView(progressViewStyle: .default)
        splashBar.progressTintColor = UIColor(red: 0.89, green: 0.79, blue: 0.56, alpha: 1)
        splashBar.trackTintColor = UIColor(white: 1, alpha: 0.12)
        splashBar.translatesAutoresizingMaskIntoConstraints = false
        splash.addSubview(splashBar)

        reloadButton = UIButton(type: .system)
        reloadButton.setTitle("重新开始", for: .normal)
        reloadButton.setTitleColor(.black, for: .normal)
        reloadButton.backgroundColor = UIColor(red: 0.89, green: 0.79, blue: 0.56, alpha: 1)
        reloadButton.layer.cornerRadius = 10
        reloadButton.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .medium)
        reloadButton.translatesAutoresizingMaskIntoConstraints = false
        reloadButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        reloadButton.isHidden = true
        splash.addSubview(reloadButton)

        NSLayoutConstraint.activate([
            splashTitle.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
            splashTitle.centerYAnchor.constraint(equalTo: splash.centerYAnchor, constant: -60),
            splashStatus.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
            splashStatus.topAnchor.constraint(equalTo: splashTitle.bottomAnchor, constant: 14),
            splashStatus.leadingAnchor.constraint(equalTo: splash.leadingAnchor, constant: 32),
            splashStatus.trailingAnchor.constraint(equalTo: splash.trailingAnchor, constant: -32),
            splashBar.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
            splashBar.topAnchor.constraint(equalTo: splashStatus.bottomAnchor, constant: 18),
            splashBar.widthAnchor.constraint(equalToConstant: 200),
            reloadButton.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
            reloadButton.topAnchor.constraint(equalTo: splashBar.bottomAnchor, constant: 24),
            reloadButton.widthAnchor.constraint(equalToConstant: 140),
            reloadButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    // MARK: - 启动流程

    private func bootstrap() {
        webView.isHidden = true
        splash.isHidden = false
        reloadButton.isHidden = true
        splashBar.progress = 0
        splashStatus.text = "正在检查游戏更新…"

        Updater.shared.start(force: false, stage: { [weak self] text, ratio in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.splashStatus.text = text
                self.splashBar.setProgress(Float(max(0, min(1, ratio))), animated: true)
            }
        }, completion: { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.loadGame()
            case .failure(let error):
                self.showSplashError("更新失败：\(error.localizedDescription)")
            }
        })
    }

    private func loadGame() {
        guard !didLoadGame else { return }
        didLoadGame = true
        let port = LocalServer.shared.port
        guard let url = URL(string: "http://127.0.0.1:\(port)/index.html") else { return }
        webView.load(URLRequest(url: url))
    }

    private func showSplashError(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.splashStatus.text = text
            self.splashBar.isHidden = true
            self.reloadButton.isHidden = false
            self.webView.isHidden = true
        }
    }

    @objc private func retryTapped() {
        splashBar.isHidden = false
        didLoadGame = false
        bootstrap()
    }

    // MARK: - 注入脚本

    private func injectedScripts() -> [WKUserScript] {
        var scripts: [WKUserScript] = []

        let bridge = """
        window.LHS_HOST = 'ios';
        window.LHSStatus = { onStatus: function (json) {
          try { window.webkit.messageHandlers.lhsStatus.postMessage(String(json)); } catch (e) {}
        }};
        window.LHS_CMD_UPDATE = function () {
          try { window.webkit.messageHandlers.lhsCmd.postMessage('update'); } catch (e) {}
        };
        (function () {
          var vp = document.querySelector('meta[name=viewport]');
          if (!vp) {
            vp = document.createElement('meta');
            vp.name = 'viewport';
            document.head.appendChild(vp);
          }
          vp.content = 'width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover';
        })();
        """
        scripts.append(WKUserScript(source: bridge, injectionTime: .atDocumentStart,
                                     forMainFrameOnly: false))

        for name in ["engine", "panel"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                scripts.append(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                            forMainFrameOnly: false))
            }
        }
        return scripts
    }
}

// MARK: - WKNavigationDelegate

extension ViewController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 页面真正起来了才撤掉启动图，避免白屏
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }
            self.webView.isHidden = false
            self.splash.isHidden = true
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showSplashError("页面加载失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showSplashError("连接失败：\(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        didLoadGame = false
        splash.isHidden = false
        splashStatus.text = "页面已重启，正在重新加载…"
        loadGame()
    }
}

// MARK: - WKUIDelegate

extension ViewController: WKUIDelegate {

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        present(alert, animated: true)
    }
}

// MARK: - JS 消息

extension ViewController: WKScriptMessageHandler {

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {
        case "lhsCmd":
            let command = (message.body as? String) ?? ""
            if command == "update" {
                checkUpdate()
            }
        default:
            break
        }
    }

    private func checkUpdate() {
        didLoadGame = false
        Updater.shared.start(force: true, stage: { [weak self] text, ratio in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.splash.isHidden = false
                self.splashBar.isHidden = false
                self.splashStatus.text = text
                self.splashBar.setProgress(Float(max(0, min(1, ratio))), animated: true)
            }
        }, completion: { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.webView.reload()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self.splash.isHidden = true
                }
            case .failure(let error):
                self.showSplashError("更新失败：\(error.localizedDescription)")
            }
        })
    }
}

