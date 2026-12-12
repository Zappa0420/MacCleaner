import XCTest

@testable import MacCleanerCore

final class OptionsTests: XCTestCase {
    func testArgumentsAreEmptyByDefault() {
        XCTAssertEqual(ScanOptions().arguments, [])
    }

    func testArgumentsListEveryPlace() {
        let options = ScanOptions(excludes: ["/Volumes/A", "/Users/me/work"], macTargets: ["/Volumes/USB"])
        XCTAssertEqual(options.arguments,
                       ["--exclude", "/Volumes/A", "--exclude", "/Users/me/work", "--mac-files-in", "/Volumes/USB"])
    }

    func testAddingNormalizesAndSkipsDuplicates() {
        let list = ScanOptions.adding(["/Volumes/USB/", "/Volumes/USB", "/Users/me/./work", "relative/path", ""],
                                      to: ["/Volumes/A"])
        XCTAssertEqual(list, ["/Volumes/A", "/Volumes/USB", "/Users/me/work"])
    }

    func testDroppingMissingTargets() {
        let options = ScanOptions(excludes: ["/Users/me/work"], macTargets: ["/Volumes/USB", "/Users/me/docs"])
        let result = options.droppingMissingTargets { $0 != "/Volumes/USB" }  // USB は取り外し済み
        XCTAssertEqual(result.options, ScanOptions(excludes: ["/Users/me/work"], macTargets: ["/Users/me/docs"]))
        XCTAssertEqual(result.missing, ["/Volumes/USB"])
        XCTAssertEqual(options.droppingMissingTargets { _ in true }.missing, [])
    }

    func testDisplayAbbreviatesHome() {
        XCTAssertEqual(ScanOptions.display("/Users/me/work", home: "/Users/me"), "~/work")
        XCTAssertEqual(ScanOptions.display("/Users/me", home: "/Users/me"), "~")
        XCTAssertEqual(ScanOptions.display("/Volumes/USB", home: "/Users/me"), "/Volumes/USB")
        XCTAssertEqual(ScanOptions.display("/Users/merlin", home: "/Users/me"), "/Users/merlin")
    }

    func testMacFilesAreGroupedByKind() {
        XCTAssertEqual(Owner.key(path: "/Volumes/USB/photos/.DS_Store", category: "macfiles", home: "/Users/me"),
                       "com.apple.finder")
        XCTAssertEqual(Owner.key(path: "/Volumes/USB/photos/._a.jpg", category: "macfiles", home: "/Users/me"),
                       "付加情報の控え（._ ファイル）")
    }
}
