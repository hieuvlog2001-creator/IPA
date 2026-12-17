import UIKit

@MainActor
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var pending: Task<Void, Never>?
    private var timer: Timer?
    private var recheckOnReturn = false
    private var checkingSaved = false

    private var login: LoginViewController? { window?.rootViewController as? LoginViewController }
    private var menu: ViewController? {
        (window?.rootViewController as? UINavigationController)?.viewControllers.first as? ViewController
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        window = MisaWindow(windowScene: windowScene)
        // Không gửi key của dịch vụ cũ sang địa chỉ mới.
        showLogin()
        window?.makeKeyAndVisible()
        if let saved = LicenseStore.read() { check(saved, fromStore: true) }
    }

    private func showLogin(_ problem: KeyValidator.Failure? = nil) {
        timer?.invalidate()
        timer = nil
        let controller = login ?? LoginViewController()
        if login == nil {
            controller.onActivate = { [weak self] input in
                if input.isEmpty, let key = LicenseStore.read() {
                    self?.check(key, fromStore: true)
                } else {
                    self?.check(input, fromStore: false)
                }
            }
            window?.rootViewController = controller
        }
        controller.display(problem, retrySaved: LicenseStore.read() != nil)
    }

    private func check(_ input: String, fromStore: Bool) {
        guard pending == nil else { return }
        timer?.invalidate()
        timer = nil
        checkingSaved = fromStore
        login?.checking()
        menu?.checkingLicense()
        pending = Task { @MainActor [weak self] in
            do {
                let key = try KeyValidator.normalize(input)
                let license = try await KeyValidator.validate(key: key, deviceID: LicenseStore.deviceID)
                guard !Task.isCancelled, let self = self else { return }
                if !fromStore {
                    LicenseStore.save(key)
                    UserDefaults.standard.removeObject(forKey: "Saved_Key")
                    UserDefaults.standard.removeObject(forKey: "App_Activated")
                }
                self.pending = nil
                self.showMenu(license)
            } catch {
                guard !Task.isCancelled, let self = self else { return }
                self.pending = nil
                let problem = error as? KeyValidator.Failure ?? .server
                if fromStore && problem.rejectsKey { LicenseStore.remove() }
                self.showLogin(problem)
            }
        }
    }

    private func showMenu(_ license: KeyValidator.License) {
        let controller = menu ?? ViewController()
        if menu == nil {
            window?.rootViewController = UINavigationController(rootViewController: controller)
        }
        controller.displayLicense(license)
        // MISA PANEL tính trạng thái online theo lần xác thực trong 5 phút gần đây.
        let delay = min(240, max(1, license.expiration.timeIntervalSinceNow))
        let next = Timer(fireAt: Date().addingTimeInterval(delay), interval: 0, target: self,
                         selector: #selector(timerFired(_:)), userInfo: nil, repeats: false)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    @objc private func timerFired(_ sender: Timer) {
        guard sender === timer else { return }
        refresh()
    }

    private func refresh() {
        guard let saved = LicenseStore.read() else {
            showLogin()
            return
        }
        check(saved, fromStore: true)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        login?.conceal()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        recheckOnReturn = menu != nil || (pending != nil && checkingSaved)
        menu?.checkingLicense()
        stopChecking()
        login?.display(nil, retrySaved: LicenseStore.read() != nil)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard recheckOnReturn else { return }
        recheckOnReturn = false
        refresh()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        stopChecking()
    }

    private func stopChecking() {
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        pending = nil
    }
}

private final class MisaWindow: UIWindow {
    override var rootViewController: UIViewController? {
        didSet {
            guard let root = rootViewController else { return }
            overrideUserInterfaceStyle = .dark
            if let nav = root as? UINavigationController,
               let page = nav.viewControllers.first as? ViewController {
                page.loadViewIfNeeded()
                guard !page.view.subviews.contains(where: { $0 is MisaBackground }) else { return }
                MisaTheme.dashboard(page.view, navigation: nav)
            } else if let login = root as? LoginViewController {
                login.loadViewIfNeeded()
                MisaTheme.login(login.view, form: login.form)
            }
        }
    }
}

private final class MisaBackground: UIView {
    private let glow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = false
        backgroundColor = MisaTheme.base
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.24, y: 0.21)
        glow.endPoint = CGPoint(x: 1.10, y: 0.90)
        glow.colors = [UIColor.misa(0x0B3021).cgColor, MisaTheme.base.cgColor]
        layer.addSublayer(glow)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        glow.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, 570))
    }
}

private extension UIColor {
    static func misa(_ rgb: Int) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

@MainActor
private enum MisaTheme {
    static let base = UIColor.misa(0x090F0D)
    private static let green = UIColor.misa(0x1AE980)
    private static let muted = UIColor.misa(0x92A29B)
    private static let white = UIColor.misa(0xF1F7F4)
    private static let card = UIColor.misa(0x101513)
    private static let edge = UIColor.misa(0x202B25)
    private static let red = UIColor.misa(0xFF656C)
    private static let name = "MISACHEAT"

    private static func background(_ root: UIView) {
        root.backgroundColor = base
        root.tintColor = green
        root.insertSubview(MisaBackground(frame: root.bounds), at: 0)
    }

    private static func box(_ view: UIView, radius: CGFloat, fill: UIColor, line: UIColor) {
        view.backgroundColor = fill
        view.layer.cornerCurve = .continuous
        view.layer.cornerRadius = radius
        view.layer.borderWidth = 1
        view.layer.borderColor = line.cgColor
    }

    private static func text(_ value: String, _ size: CGFloat, _ weight: UIFont.Weight,
                             _ color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = value
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        return label
    }

    private static func line(_ views: [UIView], gap: CGFloat = 8) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.alignment = .center
        stack.spacing = gap
        return stack
    }

    private static func column(_ views: [UIView], gap: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = gap
        return stack
    }

    private static func inset(_ stack: UIStackView, _ vertical: CGFloat, _ horizontal: CGFloat) {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.insetsLayoutMarginsFromSafeArea = false
        stack.layoutMargins = UIEdgeInsets(top: vertical, left: horizontal,
                                           bottom: vertical, right: horizontal)
    }

    private static func panel(_ contents: [UIView], spacing: CGFloat = 12) -> UIStackView {
        let section = column(contents, gap: spacing)
        inset(section, 15, 16)
        box(section, radius: 20, fill: card, line: edge)
        return section
    }

    private static func symbol(_ title: String, size: CGFloat, color: UIColor) -> UIImageView {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        let icon = UIImageView(image: UIImage(systemName: title, withConfiguration: config))
        icon.contentMode = .scaleAspectFit
        icon.tintColor = color
        icon.setContentHuggingPriority(.required, for: .horizontal)
        return icon
    }

    private static func pill(_ value: String, _ icon: String, neutral: Bool = false) -> UIStackView {
        let caption = text(value, 12, .medium, neutral ? muted : green)
        if neutral { caption.font = .monospacedSystemFont(ofSize: 12, weight: .medium) }
        let group = line([symbol(icon, size: 12, color: green), caption], gap: 6)
        inset(group, neutral ? 6 : 7, 10)
        box(group, radius: neutral ? 8 : 18,
            fill: .misa(neutral ? 0x151B18 : 0x10251B),
            line: .misa(neutral ? 0x27332C : 0x215039))
        caption.setContentHuggingPriority(.required, for: .horizontal)
        return group
    }

    private static func header() -> UIView {
        let shield = line([symbol("checkmark.shield.fill", size: 17, color: green)])
        shield.alignment = .center
        shield.widthAnchor.constraint(equalToConstant: 40).isActive = true
        shield.heightAnchor.constraint(equalToConstant: 40).isActive = true
        inset(shield, 0, 10)
        box(shield, radius: 20, fill: .misa(0x10261D), line: .misa(0x214934))
        shield.layer.cornerCurve = .circular
        let title = text("Menu " + name, 17, .bold, white)
        title.textAlignment = .center
        title.accessibilityTraits = .header
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let language = pill("Tiếng Việt", "globe")
        inset(language, 10, 12)
        return line([shield, title, language], gap: 10)
    }

    private static func emblem() -> UIView {
        let mark = text("M", 33, .black, .misa(0xF063AA))
        mark.font = UIFont(descriptor: mark.font.fontDescriptor.withSymbolicTraits(.traitItalic) ??
                            mark.font.fontDescriptor, size: 33)
        mark.textAlignment = .center
        mark.isAccessibilityElement = false
        let signature = text(name, 6, .heavy, white)
        signature.textAlignment = .center
        signature.isAccessibilityElement = false
        let logo = column([mark, signature], gap: -2)
        inset(logo, 5, 4)
        logo.widthAnchor.constraint(equalToConstant: 59).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 59).isActive = true
        box(logo, radius: 16, fill: .misa(0x160F18), line: .misa(0x26583E))
        logo.layer.shadowColor = green.cgColor
        logo.layer.shadowRadius = 18
        logo.layer.shadowOpacity = 0.27
        logo.layer.shadowOffset = CGSize(width: 0, height: 4)
        return logo
    }

    private static func profile(_ license: UIView) -> UIView {
        let title = text(name, 20, .bold, white)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let heading = column([text("Menu", 20, .bold, white), title], gap: 2)
        let status = pill("Sẵn sàng", "circle.fill")
        if let dot = status.arrangedSubviews.first as? UIImageView {
            dot.image = UIImage(systemName: "circle.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 7))
        }
        let top = line([emblem(), heading, status], gap: 12)
        let divider = UIView()
        divider.backgroundColor = edge
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let version = pill("iOS " + UIDevice.current.systemVersion, "iphone", neutral: true)
        let model = pill(UIDevice.current.model, "cpu", neutral: true)
        let device = line([version, model, UIView()], gap: 9)

        // Keep both license values supplied by the original screen.
        license.layer.borderWidth = 0
        license.backgroundColor = .clear
        for constraint in license.constraints where constraint.firstAttribute == .height &&
            constraint.secondItem == nil { constraint.constant = 39 }
        let groups = license.subviews.compactMap { $0 as? UIStackView }
        if groups.count == 2 {
            groups[0].trailingAnchor.constraint(lessThanOrEqualTo: groups[1].leadingAnchor,
                                                constant: -8).isActive = true
            for group in groups {
                group.spacing = 3
                if let caption = group.arrangedSubviews.first as? UILabel {
                    caption.font = .systemFont(ofSize: 10, weight: .medium)
                    caption.textColor = green
                }
            }
            if let key = groups[0].arrangedSubviews.last as? UILabel {
                key.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                key.textColor = muted
                key.lineBreakMode = .byTruncatingMiddle
                key.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            if let timeRow = groups[1].arrangedSubviews.last as? UIStackView {
                (timeRow.arrangedSubviews.last as? UILabel)?.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            }
            for constraint in license.constraints where constraint.firstAttribute == .leading ||
                constraint.firstAttribute == .trailing {
                if abs(constraint.constant) == 16 { constraint.constant = 0 }
            }
        }
        return panel([top, license, divider, device], spacing: 10)
    }

    private static func adjustHeight(_ button: UIButton, to height: CGFloat) {
        for c in button.constraints where c.firstAttribute == .height && c.secondItem == nil {
            if c.firstItem === button { c.constant = height }
        }
    }

    private static func targets(_ buttons: [UIButton]) -> UIView {
        let heading = column([text("Mục tiêu", 17, .bold, white),
                              text("Đã chọn 1 / " + String(buttons.count), 12, .regular, muted)], gap: 3)
        let row = line([heading, pill("Phiên bản", "square.stack")])
        for button in buttons {
            adjustHeight(button, to: 62)
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 14
            if let label = button.viewWithTag(200) as? UILabel,
               let dot = button.viewWithTag(100) {
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.70
                label.trailingAnchor.constraint(lessThanOrEqualTo: dot.leadingAnchor,
                                                constant: -7).isActive = true
                dot.isUserInteractionEnabled = false
            }
        }
        var content: [UIView] = [row]
        content.append(contentsOf: buttons)
        return panel(content, spacing: 10)
    }

    private static func buttonFill(_ first: UIColor, _ last: UIColor) -> UIImage {
        let size = CGSize(width: 150, height: 52)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [first.cgColor, last.cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors, locations: nil) else { return }
            context.cgContext.drawLinearGradient(gradient, start: .zero,
                end: CGPoint(x: size.width, y: size.height), options: [])
        }.resizableImage(withCapInsets: .zero, resizingMode: .stretch)
    }

    private static func actionStyle(_ button: UIButton, alternate: Bool) {
        adjustHeight(button, to: 52)
        // UIKit continues to own the original button and its selection state.
        let ink = alternate ? red : UIColor.misa(0x031C0E)
        let bg = alternate ? buttonFill(.misa(0x2A1517), .misa(0x241214))
                           : buttonFill(.misa(0x1AED80), .misa(0x0DE171))
        button.setBackgroundImage(bg.withRenderingMode(.alwaysOriginal), for: .normal)
        button.layer.cornerRadius = 16
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 0
        button.clipsToBounds = true
        button.setTitleColor(ink, for: .normal)
        button.setTitleColor(ink.withAlphaComponent(0.65), for: .highlighted)
        button.titleLabel?.font = .systemFont(ofSize: alternate ? 17 : 15, weight: .bold)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.69
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 32)
        button.viewWithTag(200)?.isHidden = true
        button.viewWithTag(301)?.isHidden = true
        if let indicator = button.viewWithTag(100) {
            indicator.isUserInteractionEnabled = false
            indicator.transform = CGAffineTransform(scaleX: 0.54, y: 0.54)
            indicator.layer.borderWidth = 1
            indicator.layer.borderColor = ink.withAlphaComponent(0.4).cgColor
            for c in button.constraints where c.firstItem === indicator && c.firstAttribute == .trailing {
                c.constant = 0
            }
        }
        if alternate {
            button.setImage(UIImage(systemName: "arrow.uturn.backward.circle.fill"), for: .normal)
            button.tintColor = red
            button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -10, bottom: 0, right: 0)
        }
    }

    private static func actions(_ buttons: [UIButton]) -> UIView {
        var rows: [UIView] = []
        var pair: [UIView] = []
        for (index, button) in buttons.enumerated() {
            let last = index == buttons.count - 1
            actionStyle(button, alternate: last)
            if last {
                if !pair.isEmpty { rows.append(line(pair)) }
                rows.append(button)
            } else {
                pair.append(button)
                if pair.count == 2 {
                    let row = line(pair, gap: 10)
                    row.distribution = .fillEqually
                    rows.append(row)
                    pair.removeAll()
                }
            }
        }
        return column(rows, gap: 11)
    }

    private static func information() -> UIView {
        let title = text("Thông tin", 17, .bold, white)
        let notes = ["Chọn một phiên bản game bên trên.",
                     "Trạng thái hiện tại hiển thị ở cuối màn hình.",
                     "Thẻ MISACHEAT hiển thị 4 ký tự cuối của key và hạn dùng theo giờ Việt Nam."]
        var rows: [UIView] = [title]
        for (index, note) in notes.enumerated() {
            let number = text(String(format: "%02d", index + 1), 11, .bold, green)
            number.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
            number.textAlignment = .center
            number.widthAnchor.constraint(equalToConstant: 28).isActive = true
            number.heightAnchor.constraint(equalToConstant: 28).isActive = true
            box(number, radius: 8, fill: .misa(0x12251C), line: .misa(0x214936))
            let message = text(note, 14, .regular, muted)
            message.numberOfLines = 0
            message.adjustsFontSizeToFitWidth = false
            message.setContentCompressionResistancePriority(.required, for: .vertical)
            rows.append(line([number, message], gap: 12))
        }
        return panel(rows)
    }

    static func dashboard(_ root: UIView, navigation: UINavigationController) {
        guard let scroll = root.subviews.compactMap({ $0 as? UIScrollView }).first,
              let main = scroll.subviews.compactMap({ $0 as? UIStackView }).first,
              main.arrangedSubviews.count == 4,
              let choices = main.arrangedSubviews[2] as? UIStackView,
              let controls = main.arrangedSubviews[3] as? UIStackView else { return }

        let originals = main.arrangedSubviews
        let games = choices.arrangedSubviews.compactMap { $0 as? UIButton }
        let options = controls.arrangedSubviews.compactMap { $0 as? UIButton }
        guard games.count == 2, options.count == 5 else { return }
        navigation.setNavigationBarHidden(true, animated: false)
        background(root)
        scroll.clipsToBounds = true
        main.spacing = 15

        let footer = root.subviews.first { item in
            item.subviews.contains(where: { $0 is UIActivityIndicatorView })
        }
        for c in root.constraints {
            guard let v = c.firstItem as? UIView, v === scroll || v === footer else { continue }
            if c.firstAttribute == .leading { c.constant = 16 }
            if c.firstAttribute == .trailing { c.constant = -16 }
            if c.firstAttribute == .bottom { c.constant = -8 }
        }
        for c in scroll.constraints where c.firstItem === main && c.firstAttribute == .top {
            c.constant = 10
        }
        if let footer = footer {
            box(footer, radius: 15, fill: card, line: edge)
            for child in footer.subviews {
                if let spinner = child as? UIActivityIndicatorView { spinner.color = green }
                if let label = child as? UILabel {
                    label.font = .systemFont(ofSize: 12, weight: .medium)
                    label.numberOfLines = 2
                    label.adjustsFontSizeToFitWidth = true
                    label.minimumScaleFactor = 0.78
                    if label.text == ">" { label.textColor = green }
                }
            }
        }

        // Retain all existing UIControls. Do not duplicate or change their actions.
        for item in originals { item.removeFromSuperview() }
        for button in games + options { button.removeFromSuperview() }
        main.addArrangedSubview(header())
        main.addArrangedSubview(profile(originals[1]))
        main.addArrangedSubview(targets(games))
        main.addArrangedSubview(actions(options))
        main.addArrangedSubview(information())
    }

    static func login(_ root: UIView, form: UIStackView) {
        guard !root.subviews.contains(where: { $0 is MisaBackground }) else { return }
        background(root)
        for child in form.arrangedSubviews {
            if let label = child as? UILabel {
                if label.font.pointSize >= 20 {
                    label.text = "Menu " + name
                    label.textColor = white
                    label.font = .systemFont(ofSize: 24, weight: .bold)
                    label.accessibilityTraits = .header
                } else {
                    label.textColor = muted
                    label.adjustsFontSizeToFitWidth = true
                    label.minimumScaleFactor = 0.75
                    label.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor,
                                                 constant: -32).isActive = true
                }
            } else if let field = child as? UITextField {
                box(field, radius: 14, fill: card, line: .misa(0x24523A))
                field.tintColor = green
            } else if let primary = child as? UIButton {
                box(primary, radius: 16, fill: green, line: green)
                primary.setTitleColor(base, for: .normal)
                primary.layer.shadowColor = green.cgColor
                primary.layer.shadowOpacity = 0.2
                primary.layer.shadowRadius = 16
                primary.layer.shadowOffset = CGSize(width: 0, height: 6)
                primary.subviews.compactMap { $0 as? UIActivityIndicatorView }.first?.color = base
            } else if let copy = child.subviews.compactMap({ $0 as? UIButton }).first {
                box(child, radius: 14, fill: card, line: edge)
                box(copy, radius: 10, fill: .misa(0x12291E), line: .misa(0x225338))
                copy.setTitleColor(green, for: .normal)
            }
        }
    }
}
