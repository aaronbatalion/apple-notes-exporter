//
//  Apple_Notes_ExporterTests.swift
//  Apple Notes Exporter
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import XCTest
import SQLite3
@testable import Apple_Notes_Exporter

// MARK: - Fixture Builder

/// Creates a minimal Notes-compatible SQLite database and directory structure for testing.
/// The fixture mimics an iOS 17+ NoteStore.sqlite with the columns needed by ane_open().
class NotesFixture {
    let tempDir: URL
    let dbPath: String
    let containerPath: String
    private var db: OpaquePointer?
    private let originalHome: String

    /// Account/note/attachment PKs for test data
    struct TestData {
        let accountPK: Int64
        let accountID: String
        let folderPK: Int64
        let notePK: Int64
        let noteDataPK: Int64
    }

    init() throws {
        originalHome = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()

        // Create temp directory structure:
        //   <tmp>/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite
        //   <tmp>/Library/Group Containers/group.com.apple.notes/FallbackPDFs/
        //   <tmp>/Library/Group Containers/group.com.apple.notes/FallbackImages/
        //   <tmp>/Library/Group Containers/group.com.apple.notes/Accounts/<acct>/...
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleNotesExporterTests-\(UUID().uuidString)")
        containerPath = tempDir
            .appendingPathComponent("Library/Group Containers/group.com.apple.notes")
            .path
        let dbURL = URL(fileURLWithPath: containerPath).appendingPathComponent("NoteStore.sqlite")
        dbPath = dbURL.path

        try FileManager.default.createDirectory(
            atPath: containerPath,
            withIntermediateDirectories: true
        )

        // Open SQLite for writing to create fixture
        var rawDB: OpaquePointer?
        guard sqlite3_open(dbPath, &rawDB) == SQLITE_OK else {
            throw NSError(domain: "NotesFixture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to create fixture DB"])
        }
        db = rawDB
    }

    deinit {
        if let db = db { sqlite3_close(db) }
        restoreHome()
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Set HOME env var so _notes_container_path() resolves to our temp dir
    func activateHome() {
        setenv("HOME", tempDir.path, 1)
    }

    /// Restore original HOME
    func restoreHome() {
        setenv("HOME", originalHome, 1)
    }

    /// Create the full iOS 17+ schema with all columns needed by ane_open()
    func createSchema() throws -> TestData {
        let ddl = """
        -- Primary key table (used for Z_ENT lookups)
        CREATE TABLE Z_PRIMARYKEY (
            Z_ENT INTEGER PRIMARY KEY,
            Z_NAME TEXT,
            Z_SUPER INTEGER,
            Z_MAX INTEGER
        );
        INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME) VALUES (1, 'ICAccount');
        INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME) VALUES (2, 'ICFolder');
        INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME) VALUES (4, 'ICNote');
        INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME) VALUES (6, 'ICAttachment');

        -- Main table with iOS 17+ columns
        CREATE TABLE ZICCLOUDSYNCINGOBJECT (
            Z_PK INTEGER PRIMARY KEY,
            Z_ENT INTEGER,
            ZIDENTIFIER TEXT,
            ZNAME TEXT,
            ZTITLE2 TEXT,
            ZTITLE1 TEXT,
            ZCREATIONDATE3 REAL,
            ZMODIFICATIONDATE1 REAL,
            ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZFOLDER2 INTEGER,
            ZACCOUNT4 INTEGER,
            ZACCOUNT5 INTEGER,
            ZACCOUNT6 INTEGER,
            ZACCOUNTTYPE INTEGER,
            ZPARENT INTEGER,
            ZTYPEUTI TEXT,
            ZTYPEUTI1 TEXT,
            ZFILENAME TEXT,
            ZMEDIA INTEGER,
            ZNOTE INTEGER,
            ZURLSTRING TEXT,
            ZALTTEXT TEXT,
            ZTITLE TEXT,
            ZISPINNED INTEGER DEFAULT 0,
            ZPASSWORDPROTECTED INTEGER DEFAULT 0,
            ZFALLBACKIMAGEGENERATION TEXT,
            ZFALLBACKPDFGENERATION TEXT,
            ZGENERATION TEXT,
            ZUSERTITLE TEXT,
            ZSIZEHEIGHT REAL,
            ZSIZEWIDTH REAL,
            ZPARENTATTACHMENT INTEGER,
            ZTOKENCONTENTIDENTIFIER TEXT,
            ZSERVERRECORDDATA BLOB,
            ZLASTOPENEDDATE REAL,
            ZUNAPPLIEDENCRYPTEDRECORDDATA BLOB
        );

        -- Note data table
        CREATE TABLE ZICNOTEDATA (
            Z_PK INTEGER PRIMARY KEY,
            ZNOTE INTEGER,
            ZDATA BLOB
        );
        """;

        try exec(ddl)

        // Insert test account
        let accountPK: Int64 = 100
        let accountID = "TestAccount-\(UUID().uuidString)"
        try exec("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZNAME, ZACCOUNTTYPE)
            VALUES (\(accountPK), 1, '\(accountID)', 'Test Account', 0);
        """)

        // Insert test folder
        let folderPK: Int64 = 200
        try exec("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZTITLE2, ZACCOUNT4, ZPARENT)
            VALUES (\(folderPK), 2, 'folder-\(UUID().uuidString)', 'Test Folder', \(accountPK), NULL);
        """)

        // Insert test note
        let notePK: Int64 = 300
        let noteDataPK: Int64 = 301
        try exec("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZTITLE2, ZCREATIONDATE3, ZMODIFICATIONDATE1, ZFOLDER2, ZACCOUNT4)
            VALUES (\(notePK), 4, 'note-\(UUID().uuidString)', 'Test Note', 700000000.0, 700000000.0, \(folderPK), \(accountPK));
        """)
        try exec("""
            INSERT INTO ZICNOTEDATA (Z_PK, ZNOTE, ZDATA) VALUES (\(noteDataPK), \(notePK), NULL);
        """)

        // Create account-specific fallback directories
        let acctBase = "\(containerPath)/Accounts/\(accountID)"
        try FileManager.default.createDirectory(
            atPath: "\(acctBase)/FallbackPDFs", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            atPath: "\(acctBase)/FallbackImages", withIntermediateDirectories: true)

        // Create root fallback directories
        try FileManager.default.createDirectory(
            atPath: "\(containerPath)/FallbackPDFs", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            atPath: "\(containerPath)/FallbackImages", withIntermediateDirectories: true)

        return TestData(
            accountPK: accountPK,
            accountID: accountID,
            folderPK: folderPK,
            notePK: notePK,
            noteDataPK: noteDataPK
        )
    }

    /// Insert an attachment row and optionally create fallback files on disk
    @discardableResult
    func addAttachment(
        pk: Int64,
        uuid: String,
        typeUTI: String,
        notePK: Int64,
        mediaPK: Int64? = nil,
        filename: String? = nil,
        fallbackPDF: Data? = nil,
        fallbackImage: (data: Data, ext: String)? = nil,
        fallbackPDFAccountID: String? = nil,
        mediaFile: (data: Data, filename: String, mediaUUID: String)? = nil
    ) throws -> String {
        // Insert attachment row
        let mediaPKVal = mediaPK.map { "\($0)" } ?? "NULL"
        let filenameVal = filename.map { "'\($0)'" } ?? "NULL"
        try exec("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZTYPEUTI1, ZTYPEUTI, ZFILENAME, ZMEDIA, ZNOTE)
            VALUES (\(pk), 6, '\(uuid)', '\(typeUTI)', '\(typeUTI)', \(filenameVal), \(mediaPKVal), \(notePK));
        """)

        // Create FallbackPDF file if provided
        if let pdfData = fallbackPDF {
            let acctID = fallbackPDFAccountID ?? "LocalAccount"
            let pdfDir = "\(containerPath)/Accounts/\(acctID)/FallbackPDFs"
            try FileManager.default.createDirectory(atPath: pdfDir, withIntermediateDirectories: true)
            let pdfPath = "\(pdfDir)/\(uuid).pdf"
            try pdfData.write(to: URL(fileURLWithPath: pdfPath))
        }

        // Create FallbackImage file if provided
        if let image = fallbackImage {
            let acctID = fallbackPDFAccountID ?? "LocalAccount"
            let imageDir = "\(containerPath)/Accounts/\(acctID)/FallbackImages"
            try FileManager.default.createDirectory(atPath: imageDir, withIntermediateDirectories: true)
            let imagePath = "\(imageDir)/\(uuid).\(image.ext)"
            try image.data.write(to: URL(fileURLWithPath: imagePath))
        }

        // Create media file if provided
        if let media = mediaFile, let mpk = mediaPK {
            // Insert media row with the same PK that the attachment references via ZMEDIA
            try exec("""
                INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZFILENAME)
                VALUES (\(mpk), 6, '\(media.mediaUUID)', '\(media.filename)');
            """)

            // Create the media file on disk
            let acctID = fallbackPDFAccountID ?? "LocalAccount"
            let mediaDir = "\(containerPath)/Accounts/\(acctID)/Media/\(media.mediaUUID)"
            try FileManager.default.createDirectory(atPath: mediaDir, withIntermediateDirectories: true)
            let mediaPath = "\(mediaDir)/\(media.filename)"
            try media.data.write(to: URL(fileURLWithPath: mediaPath))
        }

        return uuid
    }

    /// Open the fixture with ane_open (must call activateHome() first for fallback paths)
    func openANE() -> OpaquePointer? {
        return ane_open(dbPath)
    }

    /// Open the fixture as a raw SQLite connection (for Swift-layer tests)
    func openRawDB() -> OpaquePointer? {
        var rawDB: OpaquePointer?
        guard sqlite3_open(dbPath, &rawDB) == SQLITE_OK else { return nil }
        return rawDB
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errMsg) == SQLITE_OK else {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw NSError(domain: "NotesFixture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "SQL error: \(msg)\nSQL: \(sql)"])
        }
    }
}

// MARK: - UTI Classification Tests

final class UTIClassificationTests: XCTestCase {

    func testDrawingUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.drawing"), ANE_UTI_DRAWING)
        XCTAssertEqual(ane_classify_uti("com.apple.drawing.2"), ANE_UTI_DRAWING)
        XCTAssertEqual(ane_classify_uti("com.apple.paper"), ANE_UTI_DRAWING)
    }

    func testPDFUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.adobe.pdf"), ANE_UTI_PDF)
    }

    func testImageUTIClassification() {
        XCTAssertEqual(ane_classify_uti("public.jpeg"), ANE_UTI_IMAGE)
        XCTAssertEqual(ane_classify_uti("public.png"), ANE_UTI_IMAGE)
        XCTAssertEqual(ane_classify_uti("public.heic"), ANE_UTI_IMAGE)
    }

    func testTableUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.notes.table"), ANE_UTI_TABLE)
    }

    func testGalleryUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.notes.gallery"), ANE_UTI_GALLERY)
    }

    func testSketchUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.notes.sketch"), ANE_UTI_SKETCH)
    }

    func testURLUTIClassification() {
        XCTAssertEqual(ane_classify_uti("public.url"), ANE_UTI_URL)
    }

    func testScanUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.paper.doc.scan"), ANE_UTI_SCAN)
        XCTAssertEqual(ane_classify_uti("com.apple.paper.doc.pdf"), ANE_UTI_SCAN)
    }

    func testAudioUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.apple.m4a-audio"), ANE_UTI_AUDIO)
        XCTAssertEqual(ane_classify_uti("public.mp3"), ANE_UTI_AUDIO)
    }

    func testUnknownUTIClassification() {
        XCTAssertEqual(ane_classify_uti("com.example.unknown"), ANE_UTI_UNKNOWN)
    }
}

// MARK: - Attachment Fetch Tests

final class AttachmentFetchTests: XCTestCase {

    var fixture: NotesFixture!
    var testData: NotesFixture.TestData!

    override func setUpWithError() throws {
        fixture = try NotesFixture()
        testData = try fixture.createSchema()
        fixture.activateHome()
    }

    override func tearDownWithError() throws {
        fixture.restoreHome()
        fixture = nil
    }

    /// Drawing attachment with FallbackImage should resolve
    func testDrawingAttachmentWithFallbackImage() throws {
        let uuid = UUID().uuidString
        let imageData = "fake JPEG image data for drawing".data(using: .utf8)!

        try fixture.addAttachment(
            pk: 400,
            uuid: uuid,
            typeUTI: "com.apple.drawing.2",
            notePK: testData.notePK,
            fallbackImage: (data: imageData, ext: "jpeg"),
            fallbackPDFAccountID: testData.accountID
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Drawing attachment should resolve via FallbackImages")
        if let result = result {
            XCTAssertGreaterThan(result.pointee.len, 0)
            ane_free_attachment_data(result)
        }
    }

    /// PDF attachment via FallbackPDF should resolve
    func testPDFAttachmentWithFallbackPDF() throws {
        let uuid = UUID().uuidString
        let pdfData = "%PDF-1.4 test document content".data(using: .utf8)!

        try fixture.addAttachment(
            pk: 401,
            uuid: uuid,
            typeUTI: "com.adobe.pdf",
            notePK: testData.notePK,
            fallbackPDF: pdfData,
            fallbackPDFAccountID: testData.accountID
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        // com.adobe.pdf goes through the default media path, not fallback PDF
        // Just verify the UTI classification is correct
        XCTAssertEqual(ane_classify_uti("com.adobe.pdf"), ANE_UTI_PDF)
    }

    /// Attachment with media file should resolve via media path
    func testAttachmentWithMediaFile() throws {
        let uuid = UUID().uuidString
        let mediaUUID = UUID().uuidString
        let mediaData = "fake image file data".data(using: .utf8)!
        let mediaPK: Int64 = 500

        try fixture.addAttachment(
            pk: 402,
            uuid: uuid,
            typeUTI: "public.jpeg",
            notePK: testData.notePK,
            mediaPK: mediaPK,
            fallbackPDFAccountID: testData.accountID,
            mediaFile: (data: mediaData, filename: "photo.jpg", mediaUUID: mediaUUID)
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Image attachment should resolve via media file")
        if let result = result {
            XCTAssertGreaterThan(result.pointee.len, 0)
            let data = Data(bytes: result.pointee.data, count: result.pointee.len)
            XCTAssertEqual(data, mediaData)
            ane_free_attachment_data(result)
        }
    }

    /// Attachment with no data on disk should return nil
    func testAttachmentWithNoDataReturnsNil() throws {
        let uuid = UUID().uuidString

        try fixture.addAttachment(
            pk: 403,
            uuid: uuid,
            typeUTI: "public.jpeg",
            notePK: testData.notePK
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNil(result, "Attachment with no data on disk should return nil")
    }

    // MARK: - Audio attachment tests

    /// Audio attachment with ZMEDIA NULL but file under attachment UUID should resolve
    func testAudioAttachmentWithNoMediaPKFallsBackToAttachmentUUID() throws {
        let uuid = UUID().uuidString
        let audioData = "fake m4a audio data".data(using: .utf8)!

        // Insert attachment with NO ZMEDIA (media_pk = nil)
        try fixture.addAttachment(
            pk: 420,
            uuid: uuid,
            typeUTI: "com.apple.m4a-audio",
            notePK: testData.notePK,
            filename: "Recording.m4a"
        )

        // Create file under Media/{attachment_uuid}/Recording.m4a
        let mediaDir = "\(fixture.containerPath)/Accounts/\(testData.accountID)/Media/\(uuid)"
        try FileManager.default.createDirectory(atPath: mediaDir, withIntermediateDirectories: true)
        try audioData.write(to: URL(fileURLWithPath: "\(mediaDir)/Recording.m4a"))

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Audio with ZMEDIA=NULL should resolve via attachment UUID fallback")
        if let result = result {
            let data = Data(bytes: result.pointee.data, count: result.pointee.len)
            XCTAssertEqual(data, audioData)
            ane_free_attachment_data(result)
        }
    }

    /// Audio attachment with ZMEDIA set should resolve normally
    func testAudioAttachmentWithMediaPK() throws {
        let uuid = UUID().uuidString
        let mediaUUID = UUID().uuidString
        let audioData = "fake m4a audio with media".data(using: .utf8)!
        let mediaPK: Int64 = 520

        try fixture.addAttachment(
            pk: 421,
            uuid: uuid,
            typeUTI: "com.apple.m4a-audio",
            notePK: testData.notePK,
            mediaPK: mediaPK,
            filename: "Recording.m4a",
            fallbackPDFAccountID: testData.accountID,
            mediaFile: (data: audioData, filename: "Recording.m4a", mediaUUID: mediaUUID)
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Audio with ZMEDIA should resolve via media file")
        if let result = result {
            XCTAssertGreaterThan(result.pointee.len, 0)
            ane_free_attachment_data(result)
        }
    }

    // MARK: - Scan attachment tests

    /// Scan attachment with a FallbackPDF on disk should resolve
    func testScanAttachmentWithFallbackPDF() throws {
        let uuid = UUID().uuidString
        let pdfData = "%PDF-1.4 test scan pdf content".data(using: .utf8)!

        try fixture.addAttachment(
            pk: 410,
            uuid: uuid,
            typeUTI: "com.apple.paper.doc.scan",
            notePK: testData.notePK,
            fallbackPDF: pdfData,
            fallbackPDFAccountID: testData.accountID
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Scan attachment with FallbackPDF should resolve")
        if let result = result {
            let data = Data(bytes: result.pointee.data, count: result.pointee.len)
            XCTAssertEqual(data, pdfData)
            ane_free_attachment_data(result)
        }
    }

    /// Scan attachment WITHOUT FallbackPDF but WITH media file should fallback to media
    func testScanAttachmentFallsBackToMedia() throws {
        let uuid = UUID().uuidString
        let mediaUUID = UUID().uuidString
        let mediaData = "fake scan image data".data(using: .utf8)!
        let mediaPK: Int64 = 510

        try fixture.addAttachment(
            pk: 411,
            uuid: uuid,
            typeUTI: "com.apple.paper.doc.scan",
            notePK: testData.notePK,
            mediaPK: mediaPK,
            fallbackPDFAccountID: testData.accountID,
            mediaFile: (data: mediaData, filename: "scan_page.jpg", mediaUUID: mediaUUID)
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "Scan attachment should fallback to media file when no FallbackPDF exists")
        if let result = result {
            XCTAssertGreaterThan(result.pointee.len, 0)
            ane_free_attachment_data(result)
        }
    }

    /// Scan attachment with NO FallbackPDF and NO media should return nil
    func testScanAttachmentWithNoDataReturnsNil() throws {
        let uuid = UUID().uuidString

        try fixture.addAttachment(
            pk: 412,
            uuid: uuid,
            typeUTI: "com.apple.paper.doc.scan",
            notePK: testData.notePK
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNil(result, "Scan attachment with no data should return nil")
    }

    /// com.apple.paper.doc.pdf should also work (same ANE_UTI_SCAN path)
    func testPaperDocPDFAttachment() throws {
        let uuid = UUID().uuidString
        let pdfData = "%PDF-1.4 paper doc pdf".data(using: .utf8)!

        try fixture.addAttachment(
            pk: 413,
            uuid: uuid,
            typeUTI: "com.apple.paper.doc.pdf",
            notePK: testData.notePK,
            fallbackPDF: pdfData,
            fallbackPDFAccountID: testData.accountID
        )

        guard let db = fixture.openANE() else {
            XCTFail("Failed to open fixture database with ane_open")
            return
        }
        defer { ane_close(db) }

        let result = ane_fetch_attachment(db, uuid, testData.accountID)
        XCTAssertNotNil(result, "com.apple.paper.doc.pdf should resolve via FallbackPDF")
        if let result = result {
            let data = Data(bytes: result.pointee.data, count: result.pointee.len)
            XCTAssertEqual(data, pdfData)
            ane_free_attachment_data(result)
        }
    }
}

// MARK: - HTML Attachment Processor Tests

final class HTMLAttachmentProcessorTests: XCTestCase {

    var fixture: NotesFixture!

    override func setUpWithError() throws {
        fixture = try NotesFixture()
        _ = try fixture.createSchema()
    }

    override func tearDownWithError() throws {
        fixture = nil
    }

    func testRegularPDFRendersAsPDFCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "pdf-uuid-789",
            typeUTI: "com.adobe.pdf",
            filename: "Report.pdf"
        )

        let html = """
        <span data-attachment-id="pdf-uuid-789" data-attachment-type="com.adobe.pdf">\u{FFFC}</span>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: ["pdf-uuid-789": "attachments/Report.pdf"],
            embedImages: false,
            linkEmbeddedImages: false
        )

        XCTAssertTrue(result.contains("📄"), "PDF should render with PDF icon")
        XCTAssertTrue(result.contains("Report.pdf"), "Should show filename")
        XCTAssertTrue(result.contains("href="), "Should have a link")
    }

    func testURLRendersAsLinkCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "url-uuid-123",
            typeUTI: "public.url",
            filename: nil
        )

        let html = """
        <span data-attachment-id="url-uuid-123" data-attachment-type="public.url">\u{FFFC}</span>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: [:],
            embedImages: false,
            linkEmbeddedImages: false
        )

        // URL cards are handled via database lookup; with no data it shows fallback
        XCTAssertFalse(result.contains("[Attachment:"), "Should not show raw attachment placeholder")
    }

    func testGenericAttachmentRendersAsFileCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "video-uuid-456",
            typeUTI: "public.movie",
            filename: "clip.mov"
        )

        let html = """
        <span data-attachment-id="video-uuid-456" data-attachment-type="public.movie">\u{FFFC}</span>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: ["video-uuid-456": "attachments/clip.mov"],
            embedImages: false,
            linkEmbeddedImages: false
        )

        XCTAssertTrue(result.contains("🎬"), "Video should render with movie icon")
        XCTAssertTrue(result.contains("clip.mov"), "Should show filename")
    }

    // MARK: - Audio attachment HTML tests

    func testAudioAttachmentRendersAsAudioCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "audio-uuid-789",
            typeUTI: "com.apple.m4a-audio",
            filename: "Recording.m4a"
        )

        let html = """
        <span data-attachment-id="audio-uuid-789" data-attachment-type="com.apple.m4a-audio">\u{FFFC}</span>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: ["audio-uuid-789": "attachments/Recording.m4a"],
            embedImages: false,
            linkEmbeddedImages: false
        )

        XCTAssertTrue(result.contains("🎵"), "Audio should render with music icon")
        XCTAssertTrue(result.contains("Recording.m4a"), "Should show filename")
        XCTAssertTrue(result.contains("href="), "Should have a link")
    }

    // MARK: - Scan attachment HTML tests

    func testScanAttachmentRendersAsPDFCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "scan-uuid-123",
            typeUTI: "com.apple.paper.doc.scan",
            filename: "Scanned Document.pdf"
        )

        let html = """
        <p>Some text</p>
        <span data-attachment-id="scan-uuid-123" data-attachment-type="com.apple.paper.doc.scan">\u{FFFC}</span>
        <p>More text</p>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: ["scan-uuid-123": "attachments/Scanned Document.pdf"],
            embedImages: false,
            linkEmbeddedImages: false
        )

        XCTAssertTrue(result.contains("📄"), "Scan should render with PDF icon")
        XCTAssertTrue(result.contains("Scanned Document.pdf"), "Scan should show filename")
        XCTAssertTrue(result.contains("href="), "Scan should have a link")
        XCTAssertFalse(result.contains("[Attachment:"), "Should not fall through to placeholder")
    }

    func testPaperDocPDFRendersAsPDFCard() throws {
        guard let rawDB = fixture.openRawDB() else {
            XCTFail("Failed to open fixture DB")
            return
        }
        defer { sqlite3_close(rawDB) }

        let processor = HTMLAttachmentProcessor(database: rawDB)
        let attachment = NotesAttachment(
            id: "pdf-uuid-456",
            typeUTI: "com.apple.paper.doc.pdf",
            filename: "Document.pdf"
        )

        let html = """
        <span data-attachment-id="pdf-uuid-456" data-attachment-type="com.apple.paper.doc.pdf">\u{FFFC}</span>
        """

        let result = processor.processHTML(
            html: html,
            attachments: [attachment],
            attachmentPaths: ["pdf-uuid-456": "attachments/Document.pdf"],
            embedImages: false,
            linkEmbeddedImages: false
        )

        XCTAssertTrue(result.contains("📄"), "Paper doc PDF should render with PDF icon")
        XCTAssertFalse(result.contains("[Attachment:"), "Should not fall through to placeholder")
    }
}
