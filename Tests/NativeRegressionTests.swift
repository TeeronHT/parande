import XCTest

// Unhosted tests: compile the same non-entry-point production files into this bundle.
// The application delegate is never started; no real notebook is opened.
final class NativeRegressionTests: XCTestCase {
    func testFilesystemAndWorkspace() throws {
        try LocalFileSystemTests.main()
    }

    func testEditorLineIndex() throws {
        try EditorLineIndexTests.main()
    }

    @MainActor
    func testNativeRTFNotebook() async throws {
        try NoteStoreTests.main()
    }

    @MainActor
    func testAppKitFormattingUndo() async throws {
        try AppKitFormattingTests.main()
    }

    @MainActor
    func testDocumentSessions() async throws {
        try AppKitFormattingTests.testDocumentSessions()
    }

}
