import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        var problem: NSString?
        if FCCore.start(withError: &problem) {
#if DEBUG
            if let server = ProcessInfo.processInfo.environment["FASTCHAT_TEST_SERVER"] {
                FCCore.setUpForTests(withServer: server)
            }
#endif
            window.rootViewController = UINavigationController(rootViewController: ConversationsViewController())
        } else {
            let failed = UIViewController()
            let label = UILabel()
            label.text = (problem as String?) ?? "FastChat could not start."
            label.numberOfLines = 0
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            failed.view.backgroundColor = .systemBackground
            failed.view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: failed.view.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: failed.view.layoutMarginsGuide.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: failed.view.layoutMarginsGuide.trailingAnchor),
            ])
            window.rootViewController = failed
        }
        self.window = window
        window.makeKeyAndVisible()
    }
}
