import OneDayCore
import XCTest

/// §147 附件面板钉测：授权政策矩阵（只读现态、不发
/// 请求）、照片条拼装（排序、去重、截断）、图片
/// 接入闸与汇总文案（两条取图路共用）、视频入条命名。
/// §152 修订二续：照片条多选（切换/呈现序/确认文案）。
/// D5（台账 11）续：布局常量单源＋贴合高度三态逐值。
final class AttachmentPanelTests: XCTestCase {

    // MARK: 授权政策

    func testShowsLibraryOnlyWhenGranted() {
        XCTAssertTrue(AttachmentPanel.showsLibrary(access: .authorized))
        XCTAssertTrue(AttachmentPanel.showsLibrary(access: .limited))
        XCTAssertFalse(AttachmentPanel.showsLibrary(access: .denied))
        XCTAssertFalse(AttachmentPanel.showsLibrary(access: .notDetermined))
        XCTAssertFalse(AttachmentPanel.showsLibrary(access: .restricted))
    }

    // MARK: 照片条拼装

    func testStripKeepsPhotoOrder() {
        let ids = AttachmentPanel.recentPhotoIDs(["a", "b", "c"])
        XCTAssertEqual(ids, ["a", "b", "c"])
    }

    func testStripWithNoPhotosIsEmpty() {
        XCTAssertEqual(AttachmentPanel.recentPhotoIDs([]), [])
    }

    func testStripDedupesKeepingFirstOccurrence() {
        let ids = AttachmentPanel.recentPhotoIDs(["a", "b", "a", "c", "b"])
        XCTAssertEqual(ids, ["a", "b", "c"])
    }

    func testStripTruncatesAtLimit() {
        let ids = (0..<50).map { "p\($0)" }
        let visible = AttachmentPanel.recentPhotoIDs(ids, limit: 30)
        XCTAssertEqual(visible.count, 30)
        XCTAssertEqual(visible.last, "p29")
    }

    func testStripDefaultLimitIsThirty() {
        let ids = (0..<40).map { "p\($0)" }
        XCTAssertEqual(AttachmentPanel.recentPhotoIDs(ids).count, AttachmentPanel.stripPhotoLimit)
    }

    // MARK: 图片接入闸与文案

    func testPhotoFitsBoundary() {
        XCTAssertTrue(
            AttachmentPanel.photoFits(byteCount: AttachmentPanel.maxPhotoBytes)
        )
        XCTAssertFalse(
            AttachmentPanel.photoFits(
                byteCount: AttachmentPanel.maxPhotoBytes + 1
            )
        )
        XCTAssertTrue(AttachmentPanel.photoFits(byteCount: 0))
    }

    func testOversizedNotice() {
        XCTAssertNil(AttachmentPanel.oversizedPhotosNotice(count: 0))
        XCTAssertEqual(
            AttachmentPanel.oversizedPhotosNotice(count: 2),
            "有 2 张图片超过 20MB，未加入待发列表。"
        )
    }

    func testFailedNotice() {
        XCTAssertNil(AttachmentPanel.failedPhotosNotice(count: 0))
        XCTAssertEqual(
            AttachmentPanel.failedPhotosNotice(count: 1),
            "有 1 张图片读取失败，未加入待发列表。"
        )
    }

    // MARK: 照片条多选（§152 修订二）

    func testToggleSelectionAddsThenRemoves() {
        var selected: Set<String> = []
        selected = AttachmentPanel.toggledSelection(selected, id: "a")
        XCTAssertEqual(selected, ["a"])
        selected = AttachmentPanel.toggledSelection(selected, id: "b")
        XCTAssertEqual(selected, ["a", "b"])
        selected = AttachmentPanel.toggledSelection(selected, id: "a")
        XCTAssertEqual(selected, ["b"])
    }

    func testOrderedSelectionFollowsStripOrderNotTapOrder() {
        // 条内呈现序（新→旧）为 a,b,c：无论点选先后，
        // 批量入条序恒按呈现序
        let ordered = AttachmentPanel.orderedSelection(
            selected: ["c", "a"], stripOrder: ["a", "b", "c"]
        )
        XCTAssertEqual(ordered, ["a", "c"])
    }

    func testOrderedSelectionDropsIDsNotInStrip() {
        let ordered = AttachmentPanel.orderedSelection(
            selected: ["a", "ghost"], stripOrder: ["a", "b"]
        )
        XCTAssertEqual(ordered, ["a"])
        XCTAssertEqual(
            AttachmentPanel.orderedSelection(
                selected: [], stripOrder: ["a", "b"]
            ),
            []
        )
    }

    func testAddSelectedTitle() {
        // §461 文案：随目标图作「添加 N 个附件」；未
        // 选回 nil（确认按钮不呈现）与旧行同源
        XCTAssertNil(AttachmentPanel.addSelectedTitle(count: 0))
        XCTAssertEqual(
            AttachmentPanel.addSelectedTitle(count: 1),
            "添加 1 个附件"
        )
        XCTAssertEqual(
            AttachmentPanel.addSelectedTitle(count: 3),
            "添加 3 个附件"
        )
    }

    // MARK: 视频命名

    func testVideoFileName() {
        XCTAssertEqual(
            AttachmentPanel.videoFileName(preferredExtension: "mov"),
            "视频.mov"
        )
        XCTAssertEqual(
            AttachmentPanel.videoFileName(preferredExtension: "MP4"),
            "视频.mp4"
        )
        XCTAssertEqual(
            AttachmentPanel.videoFileName(preferredExtension: nil),
            "视频.mov"
        )
        XCTAssertEqual(
            AttachmentPanel.videoFileName(preferredExtension: ""),
            "视频.mov"
        )
        XCTAssertEqual(
            AttachmentPanel.videoFileName(preferredExtension: ".m4v"),
            "视频.m4v"
        )
    }

    // MARK: 布局常量与定高（D5，台账 11）

    func testLayoutConstants() {
        // 常量单源：与 AttachmentPanelView 引用同值
        XCTAssertEqual(AttachmentPanel.Layout.cellSize, 104)
        XCTAssertEqual(AttachmentPanel.Layout.actionHeight, 80)
        XCTAssertEqual(AttachmentPanel.Layout.titleRowHeight, 44)
        XCTAssertEqual(
            AttachmentPanel.Layout.confirmButtonHeight, 56
        )
    }

    func testFittedSheetHeightThreeStates() {
        // 无库态：32（padding）＋ 80（附件入口）＝ 112
        let noLibrary = AttachmentPanel.fittedSheetHeight(
            showsLibrary: false,
            hasSelection: false
        )
        XCTAssertEqual(noLibrary, 112)

        // 有库未选：32 ＋ 156（照片区）＋ 16 ＋ 80 ＝ 284
        let libraryNoSelection = AttachmentPanel.fittedSheetHeight(
            showsLibrary: true,
            hasSelection: false
        )
        XCTAssertEqual(libraryNoSelection, 284)

        // 有库已选：284 ＋ 16 ＋ 56（确认按钮）＝ 356
        let libraryWithSelection = AttachmentPanel.fittedSheetHeight(
            showsLibrary: true,
            hasSelection: true
        )
        XCTAssertEqual(libraryWithSelection, 356)
    }

    func testFittedSheetHeightExcludesSafeArea() {
        // D5 根因口径：贴合高只算内容、安全区不入参——系统 sheet 的
        // detent 解析值已含安全区处理，函数再加一层即多算 34.3pt
        // （装配测 testAttachPanelPresentsAtFittedHeight 钉死此口径）
        let height = AttachmentPanel.fittedSheetHeight(
            showsLibrary: false,
            hasSelection: false
        )
        XCTAssertEqual(height, 112)
    }

    // MARK: 件数上限与相机闸（文件专题④）

    func testMaxAttachmentsIsSixteen() {
        XCTAssertEqual(AttachmentPanel.maxAttachments, 16)
    }

    func testIntakeCapacityBoundaries() {
        var c = AttachmentPanel.intakeCapacity(
            existingCount: 0, incomingCount: 16)
        XCTAssertEqual(c.accepted, 16)
        XCTAssertEqual(c.rejected, 0)
        c = AttachmentPanel.intakeCapacity(
            existingCount: 0, incomingCount: 20)
        XCTAssertEqual(c.accepted, 16)
        XCTAssertEqual(c.rejected, 4)
        c = AttachmentPanel.intakeCapacity(
            existingCount: 15, incomingCount: 3)
        XCTAssertEqual(c.accepted, 1)
        XCTAssertEqual(c.rejected, 2)
        c = AttachmentPanel.intakeCapacity(
            existingCount: 16, incomingCount: 1)
        XCTAssertEqual(c.accepted, 0)
        XCTAssertEqual(c.rejected, 1)
        c = AttachmentPanel.intakeCapacity(
            existingCount: 3, incomingCount: 0)
        XCTAssertEqual(c.accepted, 0)
        XCTAssertEqual(c.rejected, 0)
    }

    func testOverLimitNotice() {
        XCTAssertNil(AttachmentPanel.overLimitNotice(rejectedCount: 0))
        XCTAssertEqual(
            AttachmentPanel.overLimitNotice(rejectedCount: 2),
            "一次最多带 16 个附件，有 2 个没加入待发列表，"
                + "先发掉或移除一些再加。")
    }

    func testCameraOversizedNotice() {
        XCTAssertEqual(
            AttachmentPanel.cameraOversizedNotice,
            "这张照片超过 20MB，未加入待发列表。")
        // 相机与相册同闸：20MB 整放行、超 1 字节拒
        XCTAssertTrue(AttachmentPanel.photoFits(
            byteCount: AttachmentPanel.maxPhotoBytes))
        XCTAssertFalse(AttachmentPanel.photoFits(
            byteCount: AttachmentPanel.maxPhotoBytes + 1))
    }
}
