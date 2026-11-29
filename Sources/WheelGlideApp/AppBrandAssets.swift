import AppKit
import Foundation

@MainActor
enum StatusBarIconKind: String, CaseIterable {
    case active = "menubar_active"
    case paused = "menubar_paused"
    case warning = "menubar_warning"

    var fallbackSystemSymbolName: String {
        switch self {
        case .active:
            return "computermouse.fill"
        case .paused, .warning:
            return "computermouse"
        }
    }
}

@MainActor
enum AppBrandAssets {
    private static let statusBarIconPointSize = NSSize(width: 18, height: 18)
    private static var cachedAppIcon: NSImage?
    private static var cachedStatusBarIcons: [StatusBarIconKind: (image: NSImage, isCustomAsset: Bool)] = [:]

    /// 确保 NSApp.applicationIconImage 绑定 Bundle 内的 AppIcon.icns，避免任何场景回退通用图标
    static func configureApplicationIcon(for app: NSApplication? = NSApp) {
        let icon = applicationIcon()
        if let app, app.applicationIconImage !== icon {
            app.applicationIconImage = icon
        }
    }

    /// 获取高清品牌应用图标（内存静态缓存，零重复磁盘解码开销）
    static func applicationIcon() -> NSImage {
        if let cachedAppIcon {
            return cachedAppIcon
        }

        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let bundleIcon = NSImage(contentsOf: icnsURL) {
            cachedAppIcon = bundleIcon
            if let app = NSApp, app.applicationIconImage !== bundleIcon {
                app.applicationIconImage = bundleIcon
            }
            return bundleIcon
        }

        if let appIcon = NSApp?.applicationIconImage {
            cachedAppIcon = appIcon
            return appIcon
        }

        let workspaceIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        cachedAppIcon = workspaceIcon
        return workspaceIcon
    }

    /// 从 Bundle.main.resourceURL/StatusBar 加载 @1x (18x18) 与 @2x (36x36) 双表示层模板图标；
    /// 将两个 NSBitmapImageRep 组装进同一张 18x18 pt 的 NSImage 并设 isTemplate = true，
    /// 若找不到资源文件（如单元测试环境），回退系统 SF Symbol 模板图标。
    static func statusBarIcon(
        for kind: StatusBarIconKind,
        accessibilityDescription: String
    ) -> (image: NSImage?, isCustomAsset: Bool) {
        if let cached = cachedStatusBarIcons[kind] {
            cached.image.isTemplate = true
            cached.image.accessibilityDescription = accessibilityDescription
            return (cached.image, cached.isCustomAsset)
        }

        if let customImage = loadCustomStatusBarTemplateImage(baseName: kind.rawValue) {
            customImage.accessibilityDescription = accessibilityDescription
            cachedStatusBarIcons[kind] = (customImage, true)
            return (customImage, true)
        }

        let fallback = NSImage(
            systemSymbolName: kind.fallbackSystemSymbolName,
            accessibilityDescription: accessibilityDescription
        )
        fallback?.isTemplate = true
        if let fallback {
            cachedStatusBarIcons[kind] = (fallback, false)
        }
        return (fallback, false)
    }

    private static func loadCustomStatusBarTemplateImage(baseName: String) -> NSImage? {
        guard let statusBarDir = Bundle.main.resourceURL?.appendingPathComponent("StatusBar", isDirectory: true) else {
            return nil
        }

        let url1x = statusBarDir.appendingPathComponent("\(baseName).png", isDirectory: false)
        let url2x = statusBarDir.appendingPathComponent("\(baseName)@2x.png", isDirectory: false)

        var reps: [NSBitmapImageRep] = []

        if let data1x = try? Data(contentsOf: url1x),
           let rep1x = NSBitmapImageRep(data: data1x) {
            rep1x.size = statusBarIconPointSize
            reps.append(rep1x)
        }

        if let data2x = try? Data(contentsOf: url2x),
           let rep2x = NSBitmapImageRep(data: data2x) {
            rep2x.size = statusBarIconPointSize
            reps.append(rep2x)
        }

        guard !reps.isEmpty else {
            return nil
        }

        let image = NSImage(size: statusBarIconPointSize)
        for rep in reps {
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        return image
    }
}
