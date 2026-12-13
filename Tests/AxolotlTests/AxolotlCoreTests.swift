import XCTest
@testable import AxolotlCore

final class AxolotlCoreTests: XCTestCase {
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
            .appendingPathComponent("axolotl-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ProjectStore(rootDirectory: tmpRoot)
        let server = AxolotlMCPServer(store: store)

        // 1. Initialize handshake
        let initResp = try XCTUnwrap(server.handleRawJSON(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        XCTAssertTrue(initResp.contains("axolotl"))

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
    }
}
