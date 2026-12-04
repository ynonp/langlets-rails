import HotwireNative
import UIKit
import WebKit

/// The native tab bar hosting the five app screens. Each tab owns its own
/// Navigator, so switching is instant and every tab keeps its webview — scroll
/// position and page state survive.
///
/// Tabs route on first selection. Feed can warm after authentication. A signed-out cold
/// launch would otherwise fire three parallel visits that all redirect to the
/// sign-in root, doing redundant work and leaving three independent copies of
/// the authentication flow alive.
@MainActor
final class AppTabBarController: UITabBarController {
    struct Tab {
        let title: String
        let path: String
        let image: String
        let selectedImage: String
        /// The Feed tab: drawn larger, as a round play button, in the accent colour.
        var isFeed = false
    }

    /// The app's accent green (`--color-app-accent` in application.tailwind.css).
    static let accentColor = UIColor(red: 29 / 255, green: 199 / 255, blue: 124 / 255, alpha: 1)

    static let tabs: [Tab] = [
        Tab(title: localizedAppString("Home", comment: "Tab title"), path: "/app", image: "house", selectedImage: "house.fill"),
        Tab(title: localizedAppString("Library", comment: "Tab title"), path: "/app/library", image: "square.grid.2x2", selectedImage: "square.grid.2x2.fill"),
        // The Feed sits in the middle as a play button: the user's own videos,
        // shuffled, full screen. See App::FeedController.
        Tab(title: localizedAppString("Feed", comment: "Tab title"), path: "/app/feed", image: "play.circle", selectedImage: "play.circle.fill", isFeed: true),
        // Vocabulary sits third, next to Create rather than next to Home: it is
        // where the words the other two tabs produce end up.
        Tab(title: localizedAppString("Vocabulary", comment: "Tab title"), path: "/app/vocabulary", image: "text.book.closed", selectedImage: "text.book.closed.fill"),
        Tab(title: localizedAppString("Create", comment: "Tab title"), path: "/app/import_requests/new", image: "plus.circle", selectedImage: "plus.circle.fill")
    ]

    /// `titles` are the four non-Feed tabs, in order — the server keeps that
    /// array at four entries so builds without the Feed tab still accept it.
    /// The Feed's title arrives separately.
    func updateTabTitles(_ titles: [String], feedTitle: String?) {
        let otherControllers = zip(Self.tabs, viewControllers ?? [])
            .filter { tab, _ in !tab.isFeed }
            .map { _, controller in controller }

        if titles.count == otherControllers.count {
            for (controller, title) in zip(otherControllers, titles) {
                controller.tabBarItem.title = title
            }
        }

        if let feedTitle, !feedTitle.isEmpty, let controller = viewControllers?[Self.feedTabIndex] {
            controller.tabBarItem.title = feedTitle
        }
    }

    static let homeTabIndex = 0
    static let feedTabIndex = tabs.firstIndex(where: \.isFeed)!
    static let createTabIndex = tabs.firstIndex(where: { $0.path == "/app/import_requests/new" })!

    private weak var navigatorDelegate: NavigatorDelegate?
    private var navigators: [Int: Navigator] = [:]
    private var needsRoute: [Bool]
    private var feedPreloadTask: Task<Void, Never>?

    init(navigatorDelegate: NavigatorDelegate) {
        needsRoute = Array(repeating: true, count: Self.tabs.count)
        super.init(nibName: nil, bundle: nil)

        self.navigatorDelegate = navigatorDelegate

        viewControllers = Self.tabs.map { tab in
            let placeholder = UIViewController()
            placeholder.tabBarItem = Self.tabBarItem(for: tab)
            return placeholder
        }

        Self.applyCompactAppearance(to: tabBar)

        // Authentication is established by the first rendered /app page.
        // Keep the navigation controls out of the signed-out experience until
        // SceneDelegate receives that page's tab-badge bridge message.
        tabBar.isHidden = true
        view.backgroundColor = appBackgroundColor
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(navigatorDelegate:) instead.")
    }

    /// Routes the initially selected tab. Call once path configuration and
    /// bridge components are registered.
    func start() {
        routeTabIfNeeded(at: selectedIndex)
    }

    var activeNavigator: Navigator {
        navigator(at: selectedIndex)
    }

    /// Re-routes the visible tab to its root and queues a fresh load for the
    /// others. Called whenever the server-side session changed under the
    /// webviews — sign-in or sign-out — since every tab's
    /// content is stale from that moment.
    func reloadAllTabs() {
        feedPreloadTask?.cancel()
        feedPreloadTask = nil
        needsRoute = Array(repeating: true, count: Self.tabs.count)
        routeTabIfNeeded(at: selectedIndex)
    }

    func selectTab(at index: Int) {
        tabSelectionChanged(to: index)
        showNavigator(at: index)
        routeTabIfNeeded(at: index)
    }

    func selectTab(named name: String) {
        guard let index = Self.tabs.firstIndex(where: {
            $0.title.caseInsensitiveCompare(name) == .orderedSame
        }) else { return }

        selectTab(at: index)
    }

    /// Reload an open tab after another tab changes the state it displays.
    /// An unopened tab will fetch current data on its first visit.
    func refreshTab(named name: String) {
        guard let index = Self.tabs.firstIndex(where: {
            $0.title.caseInsensitiveCompare(name) == .orderedSame
        }), let navigator = navigators[index] else { return }

        needsRoute[index] = false

        let proposal = VisitProposal(
            url: Self.url(for: Self.tabs[index]),
            options: VisitOptions(action: .replace),
            properties: ["presentation": "replace_root", "animated": false]
        )
        navigator.route(proposal)
    }

    // Accept only the local challenge destination, never a URL from an arbitrary host.
    @discardableResult
    func showStarterChallenge(path: String) -> Bool {
        guard path.range(of: #"^/(?:daily_challenge(?:#day-[1-5])?|daily_practice(?:\?language_code=[A-Za-z-]+)?)$"#, options: .regularExpression) != nil,
              let url = URL(string: path, relativeTo: rootURL)?.absoluteURL else { return false }
        let index = Self.homeTabIndex
        tabSelectionChanged(to: index)
        showNavigator(at: index)
        needsRoute[index] = false
        navigator(at: index).route(VisitProposal(
            url: url,
            options: VisitOptions(action: .replace),
            properties: ["presentation": "replace_root", "animated": false]
        ))
        return true
    }

    /// Land on Home with a freshly imported course as the hero — where a tapped
    /// "your course is ready" notification goes. HomeController reads
    /// `just_imported` and puts that course at the top with the JUST IMPORTED
    /// badge; an unknown slug just falls back to the ordinary Home.
    func showJustImported(courseSlug: String) {
        let index = Self.homeTabIndex
        tabSelectionChanged(to: index)
        showNavigator(at: index)

        // The tab is now routed; don't let routeTabIfNeeded overwrite this with
        // the plain start URL afterwards.
        needsRoute[index] = false

        var url = Self.url(for: Self.tabs[index])
        url = url.appending(queryItems: [URLQueryItem(name: "just_imported", value: courseSlug)])

        // replace_root, matching routeTabIfNeeded: arriving from a notification
        // should reset the tab's stack and dismiss anything modal on it, not push
        // onto whatever the user happened to leave open.
        let proposal = VisitProposal(
            url: url,
            options: VisitOptions(action: .replace),
            properties: ["presentation": "replace_root", "animated": false]
        )
        navigator(at: index).route(proposal)
    }

    /// A custom-scheme video link starts the authenticated import handoff in
    /// Create. The server handles the POST and eventual course navigation.
    func importVideo(_ videoURL: URL) {
        let index = Self.createTabIndex
        tabSelectionChanged(to: index)
        showNavigator(at: index)
        needsRoute[index] = false

        let url = rootURL.appending(path: "/app/import_requests/deeplink")
            .appending(queryItems: [URLQueryItem(name: "url", value: videoURL.absoluteString)])
        navigator(at: index).route(VisitProposal(
            url: url,
            options: VisitOptions(action: .replace),
            properties: ["presentation": "replace_root", "animated": false]
        ))
    }

    /// No tab carries a badge. The Library tab used to show imports still in
    /// flight, which competed with the app icon badge for the same attention
    /// while meaning something else entirely — the icon badge is unread
    /// notifications, and the Queue is a screen the user goes to on purpose.
    func setTabsVisible(_ visible: Bool) {
        tabBar.isHidden = !visible
    }

    /// Warm the feed after an authenticated page has rendered and had time
    /// to paint. This uses the navigator that will actually show the feed.
    func preloadFeedAfterAuthentication() {
        let index = Self.feedTabIndex
        updateFeedVisibility(isSelected: selectedIndex == index)
        guard needsRoute[index], feedPreloadTask == nil else { return }

        feedPreloadTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            guard let self else { return }
            self.feedPreloadTask = nil
            guard !self.tabBar.isHidden, self.selectedIndex != index else { return }
            self.routeTabIfNeeded(at: index, preloadingFeed: true)
        }
    }

    private func updateFeedVisibility(isSelected: Bool) {
        guard let webView = navigators[Self.feedTabIndex]?.session.webView else { return }
        guard webView.url?.path == Self.tabs[Self.feedTabIndex].path else { return }
        let event = isSelected ? "shown" : "hidden"
        webView.evaluateJavaScript("""
            if (window.langletsFeedVisible !== \(isSelected)) {
                window.langletsFeedVisible = \(isSelected);
                window.dispatchEvent(new CustomEvent('native-tab:\(event)'));
            }
            """)
    }

    /// Force-route the Home tab to its root URL, regardless of whether it
    /// has already been routed. Used by returnHome to recover from a stuck
    /// page (e.g. /profile) that clearAll alone won't replace.
    func routeHomeTab() {
        needsRoute[Self.homeTabIndex] = true
        routeTabIfNeeded(at: Self.homeTabIndex)
    }

    // MARK: - Private

    private func navigator(at index: Int) -> Navigator {
        if let navigator = navigators[index] { return navigator }

        let tab = Self.tabs[index]
        let navigator = Navigator(configuration: .init(name: tab.title, startLocation: Self.url(for: tab)),
                                  delegate: navigatorDelegate)
        navigators[index] = navigator
        guard var controllers = viewControllers else { return navigator }
        let previouslySelected = selectedIndex
        navigator.rootViewController.view.backgroundColor = appBackgroundColor
        navigator.rootViewController.tabBarItem = controllers[index].tabBarItem
        controllers[index] = navigator.rootViewController
        setViewControllers(controllers, animated: false)
        selectedIndex = previouslySelected
        return navigator
    }

    private func showNavigator(at index: Int) {
        let navigator = navigator(at: index)
        selectedViewController = navigator.rootViewController
    }

    private func routeTabIfNeeded(at index: Int, preloadingFeed: Bool = false) {
        guard needsRoute[index] else { return }
        needsRoute[index] = false

        // replace_root rather than a plain route: a re-route after an auth or
        // language change must reset the tab's stack (and dismiss any modal
        // sitting on it), not push its root onto whatever is already there.
        var url = Self.url(for: Self.tabs[index])
        if preloadingFeed {
            url = url.appending(queryItems: [URLQueryItem(name: "feed_preload", value: "1")])
        }
        let proposal = VisitProposal(
            url: url,
            options: VisitOptions(action: .replace),
            properties: ["presentation": "replace_root", "animated": false]
        )
        navigator(at: index).route(proposal)
    }

    /// Each tab retains its webview, including the open state of HTML details
    /// elements and anything playing in it. Before a tab moves to the
    /// background, close its profile menus so they are not still open when the
    /// user returns, and tell every page whether its tab is now on screen.
    ///
    /// The visibility events exist for the Feed: a background tab's WKWebView
    /// keeps running, and a YouTube iframe in it would keep playing sound over
    /// whatever tab the user moved to. feed_controller.js pauses on
    /// `native-tab:hidden` and resumes on `native-tab:shown`; other pages ignore
    /// them.
    private func tabSelectionChanged(to selectedIndex: Int) {
        updateFeedVisibility(isSelected: selectedIndex == Self.feedTabIndex)
        for (index, navigator) in navigators {
            let isSelected = index == selectedIndex
            let script = isSelected
                ? "window.dispatchEvent(new CustomEvent('native-tab:shown'))"
                : "document.querySelectorAll('[data-testid=app-profile-menu][open]').forEach((menu) => menu.removeAttribute('open')); window.dispatchEvent(new CustomEvent('native-tab:hidden'))"

            webViews(in: navigator.rootViewController.view).forEach { webView in
                if index == Self.feedTabIndex && webView.url?.path == Self.tabs[index].path {
                    if !isSelected {
                        webView.evaluateJavaScript("document.querySelectorAll('[data-testid=app-profile-menu][open]').forEach((menu) => menu.removeAttribute('open'))")
                    }
                } else {
                    webView.evaluateJavaScript(script)
                }
            }
        }
    }

    /// The tab bar's two colours, matching the web app tokens: selected tabs
    /// are `--color-app-accent`, the rest a muted blue-grey. Every icon and
    /// label goes through these, so no tab is ever plain white.
    static let unselectedColor = UIColor(red: 125 / 255, green: 142 / 255, blue: 156 / 255, alpha: 1)
    static let onAccentColor = UIColor(red: 5 / 255, green: 32 / 255, blue: 18 / 255, alpha: 1)

    /// The Feed's play disc is drawn to fit the icon slot (30pt) exactly. A
    /// 30pt SF Symbol is taller than that and pushed into the "Feed" label.
    static let feedIconSize: CGFloat = 30

    private static func tabBarItem(for tab: Tab) -> UITabBarItem {
        if tab.isFeed {
            return UITabBarItem(
                title: tab.title,
                image: feedDisc(haloAlpha: 0.18),
                selectedImage: feedDisc(haloAlpha: 0.4)
            )
        }

        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        return UITabBarItem(
            title: tab.title,
            image: UIImage(systemName: tab.image, withConfiguration: configuration),
            selectedImage: UIImage(systemName: tab.selectedImage, withConfiguration: configuration)
        )
    }

    /// A green disc with a dark play triangle and a soft halo, rendered as an
    /// original-colour image so the tab bar's tint never greys it out. The
    /// halo is the only difference between unselected and selected.
    private static func feedDisc(haloAlpha: CGFloat) -> UIImage {
        let size = CGSize(width: feedIconSize, height: feedIconSize)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            accentColor.withAlphaComponent(haloAlpha).setFill()
            UIBezierPath(ovalIn: bounds).fill()

            accentColor.setFill()
            UIBezierPath(ovalIn: bounds.insetBy(dx: 2.5, dy: 2.5)).fill()

            // Optically centred: a triangle's visual centre sits left of its box.
            let play = UIBezierPath()
            let midX = bounds.midX + 1.2
            play.move(to: CGPoint(x: midX - 4.5, y: bounds.midY - 6))
            play.addLine(to: CGPoint(x: midX + 6, y: bounds.midY))
            play.addLine(to: CGPoint(x: midX - 4.5, y: bounds.midY + 6))
            play.close()
            onAccentColor.setFill()
            play.fill()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private static func applyCompactAppearance(to tabBar: UITabBar) {
        let titleFont = UIFont.systemFont(ofSize: 10, weight: .semibold)
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        for itemAppearance in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            itemAppearance.normal.iconColor = unselectedColor
            itemAppearance.normal.titleTextAttributes = [.font: titleFont, .foregroundColor: unselectedColor]
            itemAppearance.selected.iconColor = accentColor
            itemAppearance.selected.titleTextAttributes = [.font: titleFont, .foregroundColor: accentColor]
        }
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        // iOS 26's floating bar draws its selection highlight from tintColor,
        // and some glass states ignore the appearance colours above, so set
        // both tint properties too.
        tabBar.tintColor = accentColor
        tabBar.unselectedItemTintColor = unselectedColor
    }

    private func webViews(in view: UIView) -> [WKWebView] {
        var matches = view.subviews.compactMap { $0 as? WKWebView }
        matches.append(contentsOf: view.subviews.flatMap { webViews(in: $0) })
        return matches
    }

    private static func url(for tab: Tab) -> URL {
        rootURL.appending(path: tab.path)
    }
}

// MARK: - UITabBarControllerDelegate

extension AppTabBarController: UITabBarControllerDelegate {
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        guard let index = viewControllers?.firstIndex(where: { $0 === viewController }),
              navigators[index] == nil else { return true }
        selectTab(at: index)
        return false
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        tabSelectionChanged(to: selectedIndex)
        routeTabIfNeeded(at: selectedIndex)
    }
}
