import OneDayCore
import UIKit
import XCTest
@testable import OneDayApp

/// 核对实际编译进 App 的图标注册、轮播预览和关于页的主图标位图。
final class AppIconBitmapTests: XCTestCase {

    func testPickerMatchesThemesAndInstalledIcons() throws {
        let options = AppIconOption.all
        XCTAssertEqual(options.count, 15)
        XCTAssertEqual(options.map(\.id), ["messageBlue"] + ChatThemes.all.map(\.id).filter { $0 != "messageBlue" })
        XCTAssertEqual(AppIconOption.option(forIconName: nil).id, "messageBlue")
        XCTAssertNil(options.first?.iconName)
        XCTAssertEqual(options.first?.thumbAsset, "IconThumb-Default")

        let icons = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
        let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: [String: Any]])
        XCTAssertEqual(alternates.count, options.count - 1)
        XCTAssertEqual(Set(alternates.keys), Set(options.compactMap(\.iconName)))

        for option in options {
            let theme = try XCTUnwrap(ChatThemes.registeredTheme(forID: option.id))
            XCTAssertEqual(option.displayName, L10n.string(theme.displayName))
            XCTAssertEqual(AppIconOption.option(forIconName: option.iconName).id, theme.id)
            if let name = option.iconName {
                let suffix = theme.id.prefix(1).uppercased() + theme.id.dropFirst()
                XCTAssertEqual(name, "AppIcon-\(suffix)")
                XCTAssertEqual(option.thumbAsset, "IconThumb-\(suffix)")
                XCTAssertEqual(alternates[name]?["CFBundleIconName"] as? String, name)
            }
        }
    }

    func testAllIconThumbnailsAreAvailableInTheApp() throws {
        for option in AppIconOption.all {
            let image = try XCTUnwrap(UIImage(named: option.thumbAsset), option.thumbAsset)
            XCTAssertEqual(image.size.width, image.size.height, option.thumbAsset)
            XCTAssertGreaterThanOrEqual(image.size.width * image.scale, 168, option.thumbAsset)
        }
    }

    func testSingleSizeIconsHaveCompleteDeviceAppearances() throws {
        let assets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Resources/Assets.xcassets")
        for option in AppIconOption.all {
            let name = option.iconName ?? "AppIcon"
            let directory = assets.appendingPathComponent(name + ".appiconset")
            let data = try Data(contentsOf: directory.appendingPathComponent("Contents.json"))
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let images = try XCTUnwrap(catalog["images"] as? [[String: Any]])
            let expected = name == "AppIcon" ? ["any", "dark", "tinted"] : ["any", "dark"]
            XCTAssertEqual(images.count, expected.count, name)
            var modes = Set<String>()
            for entry in images {
                // A scale here causes actool to omit iPhone and iPad home screen PNGs.
                XCTAssertNil(entry["scale"], name)
                XCTAssertEqual(entry["platform"] as? String, "ios", name)
                XCTAssertEqual(entry["size"] as? String, "1024x1024", name)
                let appearance = (entry["appearances"] as? [[String: String]])?.first
                modes.insert(appearance?["value"] ?? "any")
                let path = directory.appendingPathComponent(try XCTUnwrap(entry["filename"] as? String))
                let icon = try XCTUnwrap(UIImage(contentsOfFile: path.path)?.cgImage, path.lastPathComponent)
                XCTAssertEqual(icon.width, 1024, name)
                XCTAssertEqual(icon.height, 1024, name)
                XCTAssertTrue([CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(icon.alphaInfo), name)
            }
            XCTAssertEqual(modes, Set(expected), name)
        }
    }

    func testCarouselCanPickEveryNeighbourIncludingTheLastIcon() {
        let geometry = ArcFanGeometry(width: 390, size: 156)
        for index in AppIconOption.all.indices {
            let progress = Double(index == 0 ? 1 : index - 1)
            let card = ArcFanGeometry.placement(index: index, progress: progress, geometry: geometry)
            for reduceMotion in [true, false] {
                let hit = ArcFanGeometry.hitIndex(
                    at: card.center, progress: progress, geometry: geometry,
                    cardCount: AppIconOption.all.count, reduceMotion: reduceMotion
                )
                XCTAssertEqual(hit, index)
            }
        }
    }

    func testOldIconNamesLocateCurrentPreviews() {
        XCTAssertEqual(AppIconOption.option(forIconName: "AppIcon-ForestGreen").id, "pineInk")
        XCTAssertEqual(AppIconOption.option(forIconName: "AppIcon-InkBlack").id, "graphite")
        XCTAssertEqual(AppIconOption.option(forIconName: "AppIcon-Unknown").id, "messageBlue")
    }

    func testAppIconBitmapResolves() throws {
        let image = try XCTUnwrap(
            AppIconBitmap.image,
            "关于页主图标位图缺失"
        )
        // 最大位图口径：@3x 的 60pt 图标应为 180px 级，
        // 下限 120px 防取到小尺寸错图
        XCTAssertGreaterThanOrEqual(
            image.size.width * image.scale, 120,
            "取到的位图尺寸异常：\(image.size)@\(image.scale)x"
        )
        XCTAssertEqual(
            image.size.width, image.size.height,
            "App 图标应为正方形位图"
        )
    }

    func testAppIconViewBuilds() {
        // 保留不同尺寸的渲染覆盖。
        _ = AppIconView(size: 19, cornerRadius: 5)
        _ = AppIconView(size: 76, cornerRadius: 19)
        _ = AppIconView(size: 29, cornerRadius: 7)
    }

    func testBrandOneDayAssetResolves() throws {
        let image = try XCTUnwrap(
            UIImage(named: AppIconBitmap.brandAssetName),
            "BrandOneDay 品牌图集缺失——AppIcon loose 通道失效时关于页会无图标"
        )
        XCTAssertGreaterThan(image.size.width, 0)
    }
}
