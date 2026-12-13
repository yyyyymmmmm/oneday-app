import Foundation
import OneDayCore
import SwiftUI
import UIKit
import XCTest

@testable import OneDayApp

/// 聊天页头像不更新钉测（2026-12-02，用户真机实报
/// 「头像换了，聊天页不更新」）：断点三处——①呈现
/// 层：聊天顶簇 HubIdentityCapsule 的 live 头像子树
/// 没有换装重建键（AgentPresenceAvatar 有 .id(revi-
/// sion…) 实证口径、顶簇没挂），Store 换了图参数变
/// 了子树不换；②同步层：AgentAvatarSync 图片分支只
/// 认条目 id 相同就免下载，服务端同条目换图永远拿
/// 旧字节；③触发层：回前台时聊天页自身不刷身份面，
/// 只靠 App 级编排的守卫与节流。本组以行为测把守
/// 呈现源（Store）本体的换图语义、以结构钉把守三
/// 处接线不被回退删掉。端到端真机呈现不在本组射程。
@MainActor
final class ChatAvatarRefreshTests: XCTestCase {

    private let touchedDefaultsKeys = [
        "identity.nameCache", "identity.avatarCache",
        "identity.namePushPending", "identity.avatarPushPending",
    ]

    override func setUp() async throws {
        try await super.setUp()
        clearIdentityState()
    }

    override func tearDown() async throws {
        clearIdentityState()
        try await super.tearDown()
    }

    func testAvatarHistoryUsesPointerAndKeepsOneRowPerImage() {
        func item(_ id: String, current: Bool) -> IdentityAvatarState.Item {
            .init(id: id, kind: "image", presetId: nil, contentType: "image/jpeg",
                  bytes: 10, sha256: id, current: current, createdAt: 100, source: "app-user")
        }
        var state = IdentityAvatarState(currentId: "b", items: [
            item("a", current: true), item("b", current: false), item("a", current: false)
        ], currentUpdatedAt: 50, currentSource: nil)
        XCTAssertEqual(state.currentItem?.id, "b")
        state.select(item("a", current: true))
        state.select(item("a", current: true))
        XCTAssertEqual(state.items.map(\.id), ["a", "b"])
        XCTAssertEqual(state.items.filter(\.current).map(\.id), ["a"])
        XCTAssertEqual(state.currentId, "a")
    }

    func testInvalidPhotoPreservesLastSavedSelection() {
        let store = AgentProfileStore()
        let original = IdentityAvatarCache(selection: .preset(id: "yiriban-star"), itemID: nil,
                                           serverUpdatedAt: nil, cachedAt: Date())
        XCTAssertTrue(store.applyAvatarFromSync(cache: original, imageData: nil))
        let photo = IdentityAvatarCache(selection: .image(itemID: "new"), itemID: nil,
                                       serverUpdatedAt: nil, cachedAt: Date())
        XCTAssertFalse(store.applyAvatarFromSync(cache: photo, imageData: Data([0xff])))
        XCTAssertEqual(AgentProfileStore().avatarCache, original)
    }

    func testBubbleCornersMirrorAcrossAllFourPositions() {
        for above in [false, true] {
            for below in [false, true] {
                let joins = ChatBubbleJoins(above: above, below: below)
                let ai = joins.radii(user: false, outer: 20)
                let user = joins.radii(user: true, outer: 20)
                XCTAssertEqual(ai.topLeading, above ? 6 : 20)
                XCTAssertEqual(ai.bottomLeading, below ? 6 : 20)
                XCTAssertEqual(ai.topTrailing, 20)
                XCTAssertEqual(ai.bottomTrailing, 20)
                XCTAssertEqual(user.topTrailing, ai.topLeading)
                XCTAssertEqual(user.bottomTrailing, ai.bottomLeading)
                XCTAssertEqual(user.topLeading, 20)
                XCTAssertEqual(user.bottomLeading, 20)
            }
        }
    }

    /// 清缓存键＋缓存图文件（经 Store 本口 apply nil
    /// 清账，不另找私有路径）
    private func clearIdentityState() {
        let defaults = UserDefaults.standard
        for key in touchedDefaultsKeys {
            defaults.removeObject(forKey: key)
        }
        AgentProfileStore().applyAvatarFromSync(
            cache: nil, imageData: nil
        )
        for key in touchedDefaultsKeys {
            defaults.removeObject(forKey: key)
        }
    }

    private func solidJPEG(_ color: UIColor) -> Data {
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: 64, height: 64)
        )
        let image = renderer.image { context in
            color.setFill()
            context.fill(
                CGRect(x: 0, y: 0, width: 64, height: 64)
            )
        }
        return image.jpegData(compressionQuality: 0.9)!
    }

    // MARK: - 行为测：呈现源换图语义

    func testLegacyPresetsDisplayTiantianAndRestoreItAfterAPhoto() throws {
        let store = AgentProfileStore()
        for id in ["yiriban-sun", "yiriban-moon", "yiriban-star"] {
            XCTAssertTrue(store.applyAvatarFromSync(
                cache: IdentityAvatarCache(
                    selection: .preset(id: id), itemID: nil, serverUpdatedAt: nil, cachedAt: Date()
                ),
                imageData: nil
            ))
            XCTAssertEqual(store.currentAvatarSelection, .default)
        }
        let tiantian = try XCTUnwrap(store.avatarUIImage.pngData())
        XCTAssertTrue(store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .image(itemID: "photo"), itemID: "photo", serverUpdatedAt: nil, cachedAt: Date()
            ),
            imageData: solidJPEG(.blue)
        ))
        let photoRevision = store.revision
        XCTAssertNotEqual(store.avatarUIImage.pngData(), tiantian)
        XCTAssertTrue(store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .preset(id: AgentAvatarPreset.defaultID), itemID: nil,
                serverUpdatedAt: nil, cachedAt: Date()
            ),
            imageData: nil
        ))
        XCTAssertEqual(store.currentAvatarSelection, .default)
        XCTAssertGreaterThan(store.revision, photoRevision)
        XCTAssertEqual(store.avatarUIImage.pngData(), tiantian)
        XCTAssertFalse(store.hasCachedAvatarImage)
    }

    /// 改自定义图（2026-12-02）：新图落盘制备后呈现
    /// 源必须换成新图（烘图失效重烘），且同条目再换
    /// 图（服务端同条目换图的落地形态）同样换得动
    func testCustomImageChangeRebakesPresentationSource() {
        let store = AgentProfileStore()
        store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .image(itemID: "img-a"),
                itemID: "img-a", serverUpdatedAt: Date(),
                cachedAt: Date()
            ),
            imageData: solidJPEG(.red)
        )
        XCTAssertEqual(store.currentAvatarSelection, .custom)
        XCTAssertTrue(store.hasCachedAvatarImage)
        let redBytes = store.cachedAvatarImageData()
        XCTAssertNotNil(redBytes)
        let redRevision = store.revision

        // 同条目换图：itemID 不变、指针时刻推进、新字
        // 节落地——呈现源必须跟着换，不许认 id 免换
        store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .image(itemID: "img-a"),
                itemID: "img-a",
                serverUpdatedAt: Date().addingTimeInterval(60),
                cachedAt: Date()
            ),
            imageData: solidJPEG(.blue)
        )
        XCTAssertGreaterThan(store.revision, redRevision)
        let blueBytes = store.cachedAvatarImageData()
        XCTAssertNotNil(blueBytes)
        XCTAssertNotEqual(
            redBytes, blueBytes, "同条目换图后缓存图字节未变"
        )
        XCTAssertNotNil(store.avatarUIImage.pngData())
    }

    /// 服务端同步落地（2026-12-02）：同步入口整份替
    /// 换缓存后，呈现源（选择＋图）必须切到服务端现
    /// 行值——预置→图片的跨形态落地同样成立
    func testSyncLandingMovesPresentationSourceAcrossKinds() {
        let store = AgentProfileStore()
        store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .preset(id: "yiriban-star"),
                itemID: "preset-yiriban-star-1",
                serverUpdatedAt: Date(), cachedAt: Date()
            ),
            imageData: nil
        )
        XCTAssertEqual(
            store.currentAvatarSelection, .default
        )
        let presetRevision = store.revision

        store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .image(itemID: "img-server"),
                itemID: "img-server",
                serverUpdatedAt: Date().addingTimeInterval(30),
                cachedAt: Date()
            ),
            imageData: solidJPEG(.green)
        )
        XCTAssertEqual(store.currentAvatarSelection, .custom)
        XCTAssertTrue(store.hasCachedAvatarImage)
        XCTAssertGreaterThan(store.revision, presetRevision)
    }

    // MARK: - 结构钉：三处接线

    /// 断点①：顶簇胶囊必须带换装重建键，且两个喂入
    /// 点（聊天页顶带、内容页头）必须把 Store 修订号
    /// 喂进来——键在无人喂值时等于没接
    func testCapsuleRebuildKeyWiring() throws {
        let capsule = try codeLines(source(
            "Sources/OneDayApp/HubIdentityCapsule.swift"
        ))
        XCTAssertTrue(capsule.contains("var avatarRevision: Int"))
        XCTAssertTrue(
            capsule.contains("\\(avatarRevision)-"),
            "胶囊 live 头像未挂修订号重建键"
        )
        let header = try codeLines(source(
            "Sources/OneDayApp/ChatView+HeaderAndActions.swift"
        ))
        let hero = segment(header, from: "var headerIdentityHero")
        XCTAssertTrue(
            hero.contains(
                "avatarRevision: appState.agentProfileStore.revision"
            ),
            "聊天页顶簇未喂呈现源修订号"
        )
        let pageHeader = try codeLines(source(
            "Sources/OneDayApp/ContentPageHeader.swift"
        ))
        XCTAssertTrue(pageHeader.contains("HubIdentityCapsule("))
        XCTAssertTrue(pageHeader.contains("avatarRevision: appState.agentProfileStore.revision"))
    }

    /// 断点②：同步图片分支的免下载必须带指针时刻比
    /// 对——只认条目 id 的旧口径回来即红
    func testAvatarSyncRedownloadsOnPointerChange() throws {
        let sync = try codeLines(source(
            "Sources/OneDayApp/AgentAvatarSync.swift"
        ))
        let imageBranch = segment(sync, from: "case \"image\":")
        XCTAssertTrue(
            imageBranch.contains("pointerUnchanged"),
            "同步图片分支免下载未带指针时刻守卫"
        )
        XCTAssertTrue(
            imageBranch.contains(
                "store.avatarCache?.serverUpdatedAt"
            ),
            "免下载守卫未与本机缓存的指针时刻比对"
        )
    }

    /// 断点③：回前台（聊天页 scenePhase 处理）与进聊
    /// 天页（handleChatAppear）两处身份刷新触发必须
    /// 都在——少一处，服务端换头像就少一条进聊天页
    /// 的路
    func testIdentityRefreshTriggersOnForegroundAndChatAppear()
        throws
    {
        let chatView = try codeLines(source(
            "Sources/OneDayApp/ChatView.swift"
        ))
        let lifecycle = segment(
            chatView, from: "func chatSurfaceLifecycle"
        )
        XCTAssertTrue(
            lifecycle.contains("await appState.refreshIdentitySurfaces()"),
            "回前台（聊天页 scenePhase）未刷身份面"
        )
        let appear = segment(
            chatView, from: "func handleChatAppear()"
        )
        XCTAssertTrue(
            appear.contains(
                "refreshIdentitySurfaces(force: true)"
            ),
            "进聊天页未强制刷身份面"
        )
    }

    // MARK: - 源码工具（与 IdentityPushPendingTests 同口径）

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relative: String) throws -> String {
        try String(
            contentsOf: repoRoot()
                .appendingPathComponent(relative),
            encoding: .utf8
        )
    }

    /// 代码行视图：剔除整行注释，防 prose 提及冒充接线
    private func codeLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let t = line.trimmingCharacters(
                    in: .whitespaces
                )
                return !t.hasPrefix("///") && !t.hasPrefix("//")
            }
            .joined(separator: "\n")
    }

    /// 从标记起截到下一个同层 func 前
    private func segment(_ code: String, from marker: String) -> String {
        guard let start = code.range(of: marker) else { return "" }
        let tail = code[start.lowerBound...]
        let afterMarker = tail.index(
            tail.startIndex, offsetBy: marker.count
        )
        if let next = tail.range(
            of: "\n    func ", range: afterMarker..<tail.endIndex
        ) {
            return String(tail[..<next.lowerBound])
        }
        return String(tail)
    }
}
