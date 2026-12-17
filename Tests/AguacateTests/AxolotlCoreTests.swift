import XCTest
@testable import AguacateCore

final class AguacateCoreTests: XCTestCase {
    func testCanvasMathWorldViewRoundTripAndAnchoredZoom() {
        let vp = CanvasViewport(offsetX: 120, offsetY: -45, zoom: 1.5)
        let world = CGPoint(x: 240, y: 180)
        let view = CanvasMath.worldToView(world, viewport: vp)
        let back = CanvasMath.viewToWorld(view, viewport: vp)
        XCTAssertEqual(back.x, world.x, accuracy: 0.001)
        XCTAssertEqual(back.y, world.y, accuracy: 0.001)

        // Anchored zoom keeps exact world point stationary under cursor
        let anchor = CGPoint(x: 500, y: 300)
        let worldBefore = CanvasMath.viewToWorld(anchor, viewport: vp)
        let zoomed = CanvasMath.zoomedViewport(from: vp, factor: 1.75, anchorInView: anchor)
        let worldAfter = CanvasMath.viewToWorld(anchor, viewport: zoomed)
        XCTAssertEqual(worldAfter.x, worldBefore.x, accuracy: 0.001)
        XCTAssertEqual(worldAfter.y, worldBefore.y, accuracy: 0.001)
    }

    func testEdgeEndpointsConnectAtRectBorders() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = CGRect(x: 300, y: 0, width: 100, height: 100)
        let (start, end) = CanvasMath.edgeEndpoints(from: a, to: b)
        XCTAssertEqual(start.x, 100, accuracy: 0.01)
        XCTAssertEqual(start.y, 50, accuracy: 0.01)
        XCTAssertEqual(end.x, 300, accuracy: 0.01)
        XCTAssertEqual(end.y, 50, accuracy: 0.01)
    }

    func testMediaClassifierSupportsFormatsAndPairsLivePhotos() {
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.png")), .image)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.webp")), .image)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.bmp")), .image)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.ico")), .image)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.svg")), .image)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.gif")), .gif)
        XCTAssertEqual(MediaClassifier.classify(url: URL(fileURLWithPath: "/tmp/a.mp4")), .video)

        let heic = URL(fileURLWithPath: "/tmp/IMG_0042.HEIC")
        let mov = URL(fileURLWithPath: "/tmp/IMG_0042.MOV")
        let other = URL(fileURLWithPath: "/tmp/photo.jpg")
        let paired = MediaClassifier.pairLivePhotos(urls: [heic, mov, other])
        XCTAssertEqual(paired.count, 2)
        XCTAssertEqual(paired[0].kind, .livePhoto)
        XCTAssertEqual(paired[0].primary, heic)
        XCTAssertEqual(paired[0].pairedVideo, mov)
        XCTAssertEqual(paired[1].kind, .image)
    }

    func testMCPServerEndToEndProjectItemsAndConnections() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let server = AguacateMCPServer(store: store)

        // 1. Initialize handshake
        let initResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        XCTAssertTrue(initResp.contains("aguacate"))

        // 2. Tools list
        let toolsResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#))
        XCTAssertTrue(toolsResp.contains("add_item"))
        XCTAssertTrue(toolsResp.contains("connect_items"))

        // 3. Create project
        let createResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_project","arguments":{"name":"Architecture","backgroundOpacity":0.0}}}"#))
        XCTAssertTrue(createResp.contains("Architecture"))

        let projects = store.listProjects()
        XCTAssertEqual(projects.count, 1)
        let pid = projects[0].id

        // 4. Add two items and connect them
        _ = server.handleRawJSON(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_item","arguments":{"projectID":"\#(pid)","kind":"markdown","title":"Intro","textContent":"Hello","x":50,"y":50}}}"#)
        _ = server.handleRawJSON(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"add_item","arguments":{"projectID":"\#(pid)","kind":"code","title":"Snippet","textContent":"print(1)","x":400,"y":50}}}"#)

        let board = try XCTUnwrap(store.loadProject(id: pid))
        XCTAssertEqual(board.items.count, 2)
        XCTAssertEqual(board.backgroundOpacity, 0.0, accuracy: 0.01)

        _ = server.handleRawJSON(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"connect_items","arguments":{"projectID":"\#(pid)","fromItemID":"\#(board.items[0].id)","toItemID":"\#(board.items[1].id)","label":"flows to"}}}"#)

        let updatedBoard = try XCTUnwrap(store.loadProject(id: pid))
        XCTAssertEqual(updatedBoard.connections.count, 1)
        XCTAssertEqual(updatedBoard.connections[0].label, "flows to")

        // 5. Verify grid metadata in get_board and gridCell placement in add_item
        let getResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_board","arguments":{"projectID":"\#(pid)"}}}"#))
        XCTAssertTrue(getResp.contains("grid"))
        XCTAssertTrue(getResp.contains("A1"))

        let gridAddResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"add_item","arguments":{"projectID":"\#(pid)","kind":"markdown","title":"GridPlaced","gridCell":"C4"}}}"#))
        XCTAssertTrue(gridAddResp.contains("C4"))
    }

    func testGridCoordinateMetadataRoundTrip() throws {
        let pt = try XCTUnwrap(GridCoordinateMetadata.parseCell("C4", cellSize: 160))
        XCTAssertEqual(pt.x, 320, accuracy: 0.01)
        XCTAssertEqual(pt.y, 480, accuracy: 0.01)

        let meta = GridCoordinateMetadata.from(rect: CGRect(x: 320, y: 480, width: 300, height: 150), cellSize: 160)
        XCTAssertEqual(meta.cell, "C4")
        XCTAssertEqual(meta.col, 2)
        XCTAssertEqual(meta.row, 3)
        XCTAssertEqual(meta.colSpan, 2)
        XCTAssertEqual(meta.rowSpan, 1)
        XCTAssertEqual(meta.spanLabel, "2x1")

        XCTAssertEqual(GridCoordinateMetadata.columnLabel(for: 26), "AA")
        let negPt = try XCTUnwrap(GridCoordinateMetadata.parseCell("-B2", cellSize: 100))
        XCTAssertEqual(negPt.x, -200, accuracy: 0.01)
        XCTAssertEqual(negPt.y, 100, accuracy: 0.01)
    }

    func testLayoutEngineAlignPackNormalizeAndRotation() {
        let a = BoardItem(id: "a", kind: .image, x: 10, y: 20, width: 200, height: 100, title: "Beta")
        let b = BoardItem(id: "b", kind: .image, x: 300, y: 80, width: 100, height: 200, title: "Alpha")
        let c = BoardItem(id: "c", kind: .image, x: 120, y: 400, width: 150, height: 150, title: "Gamma")

        let alignedLeft = BoardLayoutEngine.align([a, b, c], alignment: .left)
        XCTAssertEqual(alignedLeft["a"]?.minX ?? -1, 10, accuracy: 0.01)
        XCTAssertEqual(alignedLeft["b"]?.minX ?? -1, 10, accuracy: 0.01)
        XCTAssertEqual(alignedLeft["c"]?.minX ?? -1, 10, accuracy: 0.01)

        let packed = BoardLayoutEngine.arrange([a, b, c], mode: .packOptimal, spacing: 16)
        XCTAssertEqual(packed.count, 3)
        // Verify zero overlap among packed items
        let packedRects = Array(packed.values)
        for i in 0..<packedRects.count {
            for j in (i + 1)..<packedRects.count {
                XCTAssertFalse(packedRects[i].intersects(packedRects[j]))
            }
        }

        let sameWidth = BoardLayoutEngine.normalize([a, b], mode: .sameWidth)
        XCTAssertEqual(sameWidth["a"]?.width ?? 0, 150, accuracy: 0.01)
        XCTAssertEqual(sameWidth["b"]?.width ?? 0, 150, accuracy: 0.01)
        XCTAssertEqual(sameWidth["a"]?.height ?? 0, 75, accuracy: 0.01)

        // Rotated item containment check
        let rotated = BoardItem(id: "r", kind: .shape, x: 0, y: 0, width: 200, height: 60, rotationDegrees: 90)
        XCTAssertTrue(BoardLayoutEngine.contains(worldPoint: CGPoint(x: 100, y: 110), in: rotated))
        XCTAssertFalse(BoardLayoutEngine.contains(worldPoint: CGPoint(x: 180, y: 30), in: rotated))
    }

    @MainActor
    func testSelectAllIncludesConnectionsAndStrokesPlusGroupingAndZOrder() {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-ctrl-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let ctrl = BoardController(store: store, pluginManager: PluginManager(baseDirectory: tmpRoot), isDemoMode: false)

        let i1 = ctrl.addItem(BoardItem(kind: .shape, x: 0, y: 0, width: 100, height: 60, title: "One"))
        let i2 = ctrl.addItem(BoardItem(kind: .shape, x: 200, y: 0, width: 100, height: 60, title: "Two"))
        ctrl.addConnection(BoardConnection(fromItemID: i1.id, toItemID: i2.id))
        ctrl.addStroke(InkStroke(points: [InkPoint(x: 10, y: 10), InkPoint(x: 50, y: 50)]))

        ctrl.selectAll()
        XCTAssertEqual(ctrl.selectedItemIDs.count, 2)
        XCTAssertEqual(ctrl.selectedConnectionIDs.count, 1)
        XCTAssertEqual(ctrl.selectedStrokeIDs.count, 1)

        // Dynamic grouping
        ctrl.groupSelection(name: "Hero")
        let groupedIDs = ctrl.expandedGroupIDs(for: i1.id)
        XCTAssertEqual(groupedIDs, Set([i1.id, i2.id]))
        ctrl.ungroupSelection()
        XCTAssertEqual(ctrl.expandedGroupIDs(for: i1.id), Set([i1.id]))

        // Z-order forward/backward
        ctrl.selectedItemIDs = [i1.id]
        ctrl.bringSelectionForward()
        let z1 = ctrl.project.items.first(where: { $0.id == i1.id })?.zIndex ?? 0
        let z2 = ctrl.project.items.first(where: { $0.id == i2.id })?.zIndex ?? 0
        XCTAssertGreaterThan(z1, z2)

        // Reading mode
        ctrl.toggleReadingMode()
        XCTAssertTrue(ctrl.isReadingMode)
        ctrl.setReadingMode(false)
        XCTAssertFalse(ctrl.isReadingMode)
    }

    func testPluginManagerStarterDiscoveryAndExecution() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-plugin-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let pm = PluginManager(baseDirectory: tmpRoot)
        let dir = pm.installStarterPlugin()
        XCTAssertNotNil(dir)

        let discovered = pm.discoverPlugins()
        XCTAssertEqual(discovered.count, 1)
        let plugin = try XCTUnwrap(discovered.first)
        let cmd = try XCTUnwrap(plugin.manifest.commands.first)

        var project = BoardProject(name: "TestBoard")
        project.items.append(BoardItem(kind: .markdown, x: 320, y: 160, width: 200, height: 100, title: "Alpha"))

        let result = pm.execute(plugin: plugin, command: cmd, project: project, selectedItemIDs: [])
        XCTAssertTrue(result.success)
        XCTAssertEqual(result.patch?.addItems?.count, 1)
        XCTAssertEqual(result.patch?.addItems?.first?.gridCell, "A1")
    }

    func testMultiDropGridAndDynamicOverlapResolution() {
        let dropCenter = CGPoint(x: 500, y: 400)
        let sizes = [
            CGSize(width: 200, height: 140),
            CGSize(width: 180, height: 160),
            CGSize(width: 220, height: 120),
            CGSize(width: 160, height: 160)
        ]
        let rects = BoardLayoutEngine.gridFramesForBatch(sizes: sizes, centeredAt: dropCenter, spacing: 18)
        XCTAssertEqual(rects.count, 4)

        // Zero overlap between dropped items
        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                XCTAssertFalse(rects[i].intersects(rects[j]))
            }
        }
        // Bounding box centered around dropCenter
        let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        XCTAssertEqual(union.midX, dropCenter.x, accuracy: 2.0)
        XCTAssertEqual(union.midY, dropCenter.y, accuracy: 2.0)

        // Existing item sitting right at dropCenter should be pushed clear when resolving overlaps
        let existing = BoardItem(id: "old", kind: .image, x: 420, y: 340, width: 160, height: 120)
        let dropped = BoardItem(id: "new", kind: .image, x: 410, y: 330, width: 180, height: 140)
        let resolved = BoardLayoutEngine.resolveOverlaps(fixedIDs: ["new"], items: [existing, dropped], spacing: 18)
        let movedOld = resolved["old"]
        XCTAssertNotNil(movedOld)
        XCTAssertFalse(movedOld!.intersects(dropped.frame))
    }

    func testBackpackStoreAndCropResetRoundTrip() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-backpack-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let bp = BackpackStore(baseDirectory: tmpRoot)
        let urlAsset = bp.addURL("https://developer.apple.com", title: "Apple Docs")
        let noteAsset = bp.addTextNote("Ideas for moodboard", title: "Notes")
        XCTAssertEqual(bp.loadAssets().count, 2)
        XCTAssertEqual(urlAsset.kind, .webLink)
        XCTAssertEqual(noteAsset.kind, .markdown)

        bp.removeAsset(id: urlAsset.id)
        XCTAssertEqual(bp.loadAssets().count, 1)

        var img = BoardItem(kind: .image, x: 100, y: 100, width: 200, height: 100)
        XCTAssertFalse(img.isCropped)
        img.normalizedCropRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        XCTAssertTrue(img.isCropped)

        let plain = BoardItem(kind: .plainText, x: 50, y: 50, width: 200, height: 48, textContent: "Free label")
        XCTAssertEqual(plain.kind, .plainText)
        XCTAssertEqual(plain.textContent, "Free label")
    }

    @MainActor
    func testArrowEdgeSnappingCustomizationZRankAndStorageMigration() {
        let tmpA = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-store-a-\(UUID().uuidString)", isDirectory: true)
        let tmpB = FileManager.default.temporaryDirectory
            .appendingPathComponent("aguacate-store-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpA)
            try? FileManager.default.removeItem(at: tmpB)
        }

        // Edge + corner anchor snapping attaches to all 8 outer points (sides + corners), never center
        let box = BoardItem(id: "box", kind: .shape, x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(BoardLayoutEngine.edgeAnchors(for: box).count, 8)
        let rightAnchor = BoardLayoutEngine.resolvedAnchor(for: box, anchor: .auto, towardPoint: CGPoint(x: 600, y: 150))
        XCTAssertGreaterThan(rightAnchor.point.x, 300) // outside right border (100+200+padding)
        XCTAssertEqual(rightAnchor.point.y, 150, accuracy: 0.1)
        XCTAssertEqual(rightAnchor.normal.x, 1.0, accuracy: 0.01)
        let cornerAnchor = BoardLayoutEngine.resolvedAnchor(for: box, anchor: .topRight, towardPoint: .zero)
        XCTAssertGreaterThan(cornerAnchor.point.x, 300)
        XCTAssertLessThan(cornerAnchor.point.y, 100)

        // Controller inspector: text size, stroke width, arrow curve/heads/reverse, Z-rank slider
        let storeA = ProjectStore(rootDirectory: tmpA)
        let ctrl = BoardController(store: storeA, pluginManager: PluginManager(baseDirectory: tmpA), backpackStore: BackpackStore(baseDirectory: tmpA))
        let a = ctrl.addItem(BoardItem(kind: .plainText, x: 0, y: 0, width: 200, height: 60, textContent: "Hello"))
        let b = ctrl.addItem(BoardItem(kind: .shape, x: 300, y: 0, width: 120, height: 80, title: "Node"))
        let c = ctrl.addItem(BoardItem(kind: .shape, x: 500, y: 0, width: 120, height: 80, title: "End"))

        ctrl.selectedItemIDs = [a.id]
        ctrl.setSelectionFontSize(28)
        XCTAssertEqual(ctrl.project.items.first(where: { $0.id == a.id })?.fontSize, 28)

        ctrl.setSelectionLayerRank(2, recordUndo: true)
        XCTAssertEqual(ctrl.selectionLayerRank, 2)
        ctrl.setSelectionLayerRank(0, recordUndo: false)
        XCTAssertEqual(ctrl.selectionLayerRank, 0)

        ctrl.addConnection(BoardConnection(fromItemID: b.id, toItemID: c.id, fromAnchor: .right, toAnchor: .left, curveStyle: .curved))
        ctrl.setSelectionConnectionCurve(.elbow)
        ctrl.setSelectionConnectionHeads(start: .dot, end: .diamond)
        ctrl.reverseSelectionConnections()
        let updatedConn = ctrl.project.connections.first
        XCTAssertEqual(updatedConn?.curveStyle, .elbow)
        XCTAssertEqual(updatedConn?.fromItemID, c.id)
        XCTAssertEqual(updatedConn?.toItemID, b.id)
        XCTAssertEqual(updatedConn?.startHead, .diamond)
        XCTAssertEqual(updatedConn?.endHead, .dot)

        // Project storage migration preserves existing projects in new folder
        ctrl.flushPendingSave()
        storeA.migrateProjects(to: tmpB)
        let storeB = ProjectStore(rootDirectory: tmpB)
        XCTAssertEqual(storeB.listProjects().count, storeA.listProjects().count)

        // Eraser splits a stroke cleanly in two when erasing its middle
        ctrl.addStroke(InkStroke(points: [
            InkPoint(x: 0, y: 0), InkPoint(x: 20, y: 0), InkPoint(x: 40, y: 0),
            InkPoint(x: 60, y: 0), InkPoint(x: 80, y: 0), InkPoint(x: 100, y: 0)
        ]))
        let erased = ctrl.eraseStrokes(atWorldPoint: CGPoint(x: 50, y: 0), worldRadius: 15, recordUndo: true)
        XCTAssertTrue(erased)
        XCTAssertEqual(ctrl.project.strokes.count, 2)

        // Title alignment, dash spacing, arrow label font size, and closed ink stroke fill
        ctrl.selectedItemIDs = [b.id]
        ctrl.setSelectionTitleAlignment(.right)
        XCTAssertEqual(ctrl.project.items.first(where: { $0.id == b.id })?.titleAlignment, .right)
        ctrl.setSelectionDashSpacing(16)
        XCTAssertEqual(ctrl.project.items.first(where: { $0.id == b.id })?.dashSpacing ?? 0, 16, accuracy: 0.01)

        ctrl.selectedConnectionIDs = [ctrl.project.connections[0].id]
        ctrl.setSelectionArrowLabelFontSize(22)
        ctrl.setSelectionArrowLabelColor("#FECA57")
        XCTAssertEqual(ctrl.project.connections[0].labelFontSize, 22, accuracy: 0.01)
        XCTAssertEqual(ctrl.project.connections[0].labelColorHex, "#FECA57")

        // Independent text color on frame/shape
        ctrl.selectedItemIDs = [b.id]
        ctrl.setSelectionTextColor("#1DD1A1")
        XCTAssertEqual(ctrl.project.items.first(where: { $0.id == b.id })?.textColorHex, "#1DD1A1")

        let closedStroke = InkStroke(
            points: [InkPoint(x: 0, y: 0), InkPoint(x: 50, y: 0), InkPoint(x: 50, y: 50), InkPoint(x: 0, y: 50)],
            isClosed: true
        )
        ctrl.addStroke(closedStroke)
        ctrl.selectedStrokeIDs = [closedStroke.id]
        ctrl.setSelectedStrokeFill(colorHex: "#48DBFB", opacity: 0.6)
        let savedStroke = ctrl.project.strokes.first(where: { $0.id == closedStroke.id })
        XCTAssertEqual(savedStroke?.fillColorHex, "#48DBFB")
        XCTAssertEqual(savedStroke?.fillOpacity ?? 0, 0.6, accuracy: 0.01)
    }

    func testQuickShapeRecognizerDetectsLineCircleTriangleAndRectangle() throws {
        // 1. Straight line
        let linePts = (0...10).map { i in InkPoint(x: Double(i) * 20.0, y: Double(i) * 2.0 + sin(Double(i)) * 2.0) }
        let lineRes = try XCTUnwrap(QuickShapeRecognizer.recognize(points: linePts))
        XCTAssertEqual(lineRes.kind, .line)
        XCTAssertFalse(lineRes.isClosed)
        XCTAssertEqual(lineRes.points.count, 2)

        // 2. Circle
        let circlePts = (0...36).map { i -> InkPoint in
            let a = Double(i) / 36.0 * .pi * 2.0
            return InkPoint(x: 200 + cos(a) * 80, y: 200 + sin(a) * 80)
        }
        let circleRes = try XCTUnwrap(QuickShapeRecognizer.recognize(points: circlePts))
        XCTAssertEqual(circleRes.kind, .circle)
        XCTAssertTrue(circleRes.isClosed)

        // 3. Triangle
        var triPts: [InkPoint] = []
        let tA = CGPoint(x: 100, y: 0), tB = CGPoint(x: 200, y: 180), tC = CGPoint(x: 0, y: 180)
        for seg in [(tA, tB), (tB, tC), (tC, tA)] {
            for k in 0..<8 {
                let t = Double(k) / 8.0
                triPts.append(InkPoint(x: Double(seg.0.x) + (Double(seg.1.x) - Double(seg.0.x)) * t, y: Double(seg.0.y) + (Double(seg.1.y) - Double(seg.0.y)) * t))
            }
        }
        triPts.append(InkPoint(x: Double(tA.x), y: Double(tA.y)))
        let triRes = try XCTUnwrap(QuickShapeRecognizer.recognize(points: triPts))
        XCTAssertEqual(triRes.kind, .triangle)
        XCTAssertTrue(triRes.isClosed)

        // 4. Rectangle
        var rectPts: [InkPoint] = []
        let r0 = CGPoint(x: 0, y: 0), r1 = CGPoint(x: 240, y: 0), r2 = CGPoint(x: 240, y: 120), r3 = CGPoint(x: 0, y: 120)
        for seg in [(r0, r1), (r1, r2), (r2, r3), (r3, r0)] {
            for k in 0..<6 {
                let t = Double(k) / 6.0
                rectPts.append(InkPoint(x: Double(seg.0.x) + (Double(seg.1.x) - Double(seg.0.x)) * t, y: Double(seg.0.y) + (Double(seg.1.y) - Double(seg.0.y)) * t))
            }
        }
        rectPts.append(InkPoint(x: 0, y: 0))
        let rectRes = try XCTUnwrap(QuickShapeRecognizer.recognize(points: rectPts))
        XCTAssertEqual(rectRes.kind, .rectangle)
        XCTAssertTrue(rectRes.isClosed)
    }

    @MainActor
    func testWindowHUDHitTestingNeverBlocksCanvas() throws {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AguacateHitTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectStore(rootDirectory: tempDir)
        let bc = BoardController(store: store)
        let wc = AguacateWindowController(boardController: bc)
        guard let win = wc.window, let content = win.contentView else {
            XCTFail("Missing window/contentView")
            return
        }
        win.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: true)
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Open and close QuickEditor, Layers, Backpack, CommandPalette
        let item = bc.addItem(BoardItem(kind: .shape, x: 400, y: 200, width: 200, height: 100, title: "Test"))
        bc.openQuickEditor(itemID: item.id)
        bc.isLayersPanelOpen = true
        bc.isBackpackOpen = true
        bc.isCommandPaletteOpen = true
        bc.onHUDVisibilityChanged?()
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Now close all panels immediately (just like clicking canvas or Done) with ZERO animation wait
        bc.closeQuickEditor()
        bc.isLayersPanelOpen = false
        bc.isBackpackOpen = false
        bc.isCommandPaletteOpen = false
        bc.clearSelection()
        bc.onHUDVisibilityChanged?()
        content.layoutSubtreeIfNeeded()

        // Verify no closed modal/drawer HUD remains visible or hit-testable
        for sub in content.subviews where sub !== wc.canvasView {
            let name = String(describing: type(of: sub))
            if name.contains("QuickEditor") || name.contains("LayersPanel") || name.contains("BackpackPanel") || name.contains("CommandPalette") || name.contains("SelectionInspector") {
                XCTAssertTrue(sub.isHidden, "\(name) should be synchronously hidden on close")
            }
        }

        // Test grid across the entire middle & upper-middle canvas (excluding compact top/bottom pill strips)
        var blockedPoints: [(Int, Int, String)] = []
        for y in stride(from: 90, through: 780, by: 40) {
            for x in stride(from: 40, through: 1400, by: 40) {
                let pt = NSPoint(x: x, y: y)
                let hit = content.hitTest(pt)
                if hit !== wc.canvasView {
                    blockedPoints.append((x, y, String(describing: hit.map { type(of: $0) })))
                }
            }
        }
        XCTAssertTrue(blockedPoints.isEmpty, "Found \(blockedPoints.count) canvas points blocked by non-canvas views: \(blockedPoints.prefix(5))")
    }

    @MainActor
    func testWindowGeometryPersistenceAndOffscreenFallback() throws {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AguacateWindowState-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectStore(rootDirectory: tempDir)
        let savedState = WindowGeometryState(x: 180, y: 120, width: 980, height: 640, isFullScreen: true, isZoomed: false)
        var prefs = store.loadPreferences()
        prefs.lastWindowState = savedState
        store.savePreferences(prefs)

        let reloaded = store.loadPreferences()
        XCTAssertEqual(reloaded.lastWindowState, savedState)

        // Matching screen keeps saved origin & size
        let primary = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let matched = savedState.resolvedRect(forVisibleScreens: [primary], primaryVisibleFrame: primary)
        XCTAssertEqual(matched.origin.x, 180, accuracy: 0.5)
        XCTAssertEqual(matched.origin.y, 120, accuracy: 0.5)
        XCTAssertEqual(matched.width, 980, accuracy: 0.5)
        XCTAssertEqual(matched.height, 640, accuracy: 0.5)

        // Disconnected external monitor centers cleanly on primary screen while preserving size
        let offscreen = WindowGeometryState(x: 3400, y: 200, width: 920, height: 600, isFullScreen: false, isZoomed: false)
        let fallback = offscreen.resolvedRect(forVisibleScreens: [primary], primaryVisibleFrame: primary)
        XCTAssertTrue(primary.contains(fallback))
        XCTAssertEqual(fallback.width, 920, accuracy: 0.5)
        XCTAssertEqual(fallback.height, 600, accuracy: 0.5)

        // Window controller initializes with persisted non-fullscreen frame
        let bc = BoardController(store: store)
        let wc = AguacateWindowController(boardController: bc)
        let restored = try XCTUnwrap(wc.window?.frame)
        XCTAssertEqual(restored.width, 980, accuracy: 2.0)
        XCTAssertEqual(restored.height, 640, accuracy: 2.0)
    }

    @MainActor
    func testSketchStyleIntensityAndLabelOnStrokesAndShapes() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AguacateSketchLabel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectStore(rootDirectory: tempDir)
        let bc = BoardController(store: store)
        let stroke = InkStroke(
            points: [InkPoint(x: 0, y: 0), InkPoint(x: 120, y: 0), InkPoint(x: 120, y: 80), InkPoint(x: 0, y: 80), InkPoint(x: 0, y: 0)],
            isClosed: true
        )
        bc.addStroke(stroke)
        bc.selectedStrokeIDs = [stroke.id]
        bc.setSelectionSketchStyle(.rough)
        bc.setSelectionSketchIntensity(2.4, recordUndo: true)
        bc.updateStroke(id: stroke.id, recordUndo: false) { $0.label = "Polygon Label" }
        bc.setSelectionTextColor("#FFE082")
        bc.setSelectionFontSize(18.0, recordUndo: false)
        bc.flushPendingSave()

        let reloaded = try XCTUnwrap(store.loadProject(id: bc.project.id))
        let saved = try XCTUnwrap(reloaded.strokes.first(where: { $0.id == stroke.id }))
        XCTAssertEqual(saved.sketchStyle, .rough)
        XCTAssertEqual(saved.sketchIntensity, 2.4, accuracy: 0.01)
        XCTAssertEqual(saved.label, "Polygon Label")
        XCTAssertEqual(saved.labelColorHex, "#FFE082")
        XCTAssertEqual(saved.labelFontSize, 18.0, accuracy: 0.01)
    }

    @MainActor
    func testUnifiedLayerOrderingAndStrokeVertexArrowSnapping() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AguacateUnifiedZ-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProjectStore(rootDirectory: tempDir)
        let bc = BoardController(store: store)
        let photo = bc.addItem(BoardItem(kind: .shape, x: 0, y: 0, width: 200, height: 140, title: "Card"))
        let poly = InkStroke(
            points: [
                InkPoint(x: 50, y: 50),
                InkPoint(x: 200, y: 50),
                InkPoint(x: 125, y: 180),
                InkPoint(x: 50, y: 50)
            ],
            isClosed: true
        )
        XCTAssertTrue(poly.isEditablePolygon)
        XCTAssertEqual(poly.uniqueVertexCount, 3)
        bc.addStroke(poly)

        // Initially the newly drawn polygon sits in front of the shape item
        let initialPolyZ = try XCTUnwrap(bc.project.strokes.first?.zIndex)
        let initialItemZ = try XCTUnwrap(bc.project.items.first(where: { $0.id == photo.id })?.zIndex)
        XCTAssertGreaterThan(initialPolyZ, initialItemZ)

        // Send drawn polygon behind the item
        bc.selectedStrokeIDs = [poly.id]
        bc.selectedItemIDs.removeAll()
        bc.sendSelectionToBack()
        let backPolyZ = try XCTUnwrap(bc.project.strokes.first?.zIndex)
        let afterItemZ = try XCTUnwrap(bc.project.items.first(where: { $0.id == photo.id })?.zIndex)
        XCTAssertLessThan(backPolyZ, afterItemZ)
        XCTAssertEqual(bc.selectionLayerRank, 0)

        // Bring polygon back to front via animated depth rank slider API
        bc.setSelectionLayerRank(bc.visibleLayerCount - 1, recordUndo: true)
        let frontPolyZ = try XCTUnwrap(bc.project.strokes.first?.zIndex)
        let finalItemZ = try XCTUnwrap(bc.project.items.first(where: { $0.id == photo.id })?.zIndex)
        XCTAssertGreaterThan(frontPolyZ, finalItemZ)

        // Connect an arrow directly from vertex #1 of the drawn polygon to the card
        let arrow = BoardConnection(
            toItemID: photo.id,
            fromStrokeID: poly.id,
            fromStrokeVertexIndex: 1,
            fromAnchor: .auto,
            toAnchor: .left
        )
        bc.addConnection(arrow)
        bc.flushPendingSave()

        let reloaded = try XCTUnwrap(store.loadProject(id: bc.project.id))
        let savedConn = try XCTUnwrap(reloaded.connections.first(where: { $0.id == arrow.id }))
        XCTAssertEqual(savedConn.fromStrokeID, poly.id)
        XCTAssertEqual(savedConn.fromStrokeVertexIndex, 1)
        XCTAssertEqual(savedConn.toItemID, photo.id)
    }
}
