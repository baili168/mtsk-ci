import UIKit

@main
final class ShareSenderApp: UIResponder, UIApplicationDelegate {}

@objc(ShareSenderScene)
final class ShareSenderScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = ShareController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

private final class ShareController: UIViewController {
    private let status = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.85)
        ])
        for ext in ["xbs", "json"] {
            let button = UIButton(type: .system, primaryAction: UIAction(title: "Share \(ext)") { [weak self] _ in
                self?.share(ext)
            })
            button.accessibilityIdentifier = "sender.\(ext)"
            stack.addArrangedSubview(button)
        }
        status.numberOfLines = 0
        stack.addArrangedSubview(status)
    }

    private func share(_ ext: String) {
        do {
            let data = ext == "xbs" ? Self.nativeFixture() : Data(#"[{"bookSourceName":"交接测试阅读","bookSourceUrl":"https://json-share.invalid"}]"#.utf8)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("书源测试（副本） (1).\(ext)")
            try data.write(to: url, options: .atomic)
            status.text = "\(url.lastPathComponent) · \(data.count) bytes"
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = status
            present(sheet, animated: true)
        } catch {
            status.text = error.localizedDescription
        }
    }

    private static func nativeFixture() -> Data {
        // JSON whitespace preserves the synthetic rule. XBSEncoder adds a 4-byte length.
        var json = Data(#"{"交接测试原生":{"sourceName":"交接测试原生","sourceUrl":"https://xbs-share.invalid","sourceType":"text","searchBook":{"validConfig":true,"requestInfo":"https://xbs-share.invalid/search","parserID":"DOM","list":"//li","bookName":"//a/text()","detailUrl":"//a/@href"}}}"#.utf8)
        json.append(Data(repeating: 0x20, count: 293_828 - 4 - json.count))
        let bytes = XBSEncoder.encode(json)
        precondition(bytes.count == 293_828)
        return bytes
    }
}
