import XCTest

@testable import MacCleanerCore

final class OptionsTests: XCTestCase {
    private let allLocal = ["-c", "logs", "-c", "temp", "-c", "caches", "-c", "orphans",
                            "-c", "launchagents", "-c", "leftovers"]

    func testDefaultScansEverythingOnThisMacOnly() {
        XCTAssertEqual(ScanOptions().arguments, allLocal)
        XCTAssertTrue(ScanOptions().hasAnythingToScan)
    }

    func testArgumentsListEveryPlace() {
        let options = ScanOptions(excludes: ["/Volumes/A", "/Users/me/work"], macTargets: ["/Volumes/USB"])
        XCTAssertEqual(options.arguments,
                       allLocal + ["-c", "macfiles", "--exclude", "/Volumes/A", "--exclude", "/Users/me/work",
                                   "--mac-files-in", "/Volumes/USB"])
    }

    func testUncheckedCategoriesAndPlacesAreNotScanned() {
        let options = ScanOptions(excludes: ["/Users/me/work"], macTargets: ["/Volumes/USB", "/Volumes/NAS"],
                                  disabledTargets: ["/Volumes/NAS"],
                                  disabledCategories: ["temp", "caches", "orphans", "launchagents", "leftovers"])
        XCTAssertEqual(options.arguments,
                       ["-c", "logs", "-c", "macfiles", "--exclude", "/Users/me/work", "--mac-files-in", "/Volumes/USB"])
    }

    func testOnlyAnExternalDiskCanBeScanned() {
        let options = ScanOptions(macTargets: ["/Volumes/USB"],
                                  disabledCategories: Set(ScanOptions.localCategories))
        XCTAssertEqual(options.arguments, ["-c", "macfiles", "--mac-files-in", "/Volumes/USB"])
    }

    func testNothingSelectedScansNothing() {
        // 種類の指定を省くと CLI は「すべて」を探すので、何も選ばれていないときも種類を明示する
        let options = ScanOptions(macTargets: ["/Volumes/USB"], disabledTargets: ["/Volumes/USB"],
                                  disabledCategories: Set(ScanOptions.localCategories))
        XCTAssertFalse(options.hasAnythingToScan)
        XCTAssertEqual(options.arguments, ["-c", "macfiles"])
    }

    func testVolumeKind() {
        XCTAssertEqual(VolumeKind.classify(isLocal: true, isInternal: true), .builtIn)
        XCTAssertEqual(VolumeKind.classify(isLocal: true, isInternal: false), .external)
        XCTAssertEqual(VolumeKind.classify(isLocal: false, isInternal: nil), .network)
        XCTAssertEqual(VolumeKind.classify(isLocal: nil, isInternal: nil), .external)  // 不明なら注意を促す側
        XCTAssertFalse(VolumeKind.builtIn.needsWarning)
        XCTAssertTrue(VolumeKind.external.needsWarning && VolumeKind.network.needsWarning)
    }

    func testCountUnderPlaces() {
        let paths = ["/Volumes/USB/a/.DS_Store", "/Volumes/USB2/.DS_Store", "/Users/me/Library/Logs/a.log"]
        XCTAssertEqual(ScanOptions.count(paths, under: ["/Volumes/USB"]), 1)
        XCTAssertEqual(ScanOptions.count(paths, under: ["/Volumes/USB", "/Volumes/USB2/"]), 2)
        XCTAssertEqual(ScanOptions.count(paths, under: []), 0)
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
        // チェックを外している場所は、見つからなくても知らせない
        var unchecked = options
        unchecked.disabledTargets = ["/Volumes/USB"]
        XCTAssertEqual(unchecked.droppingMissingTargets { $0 != "/Volumes/USB" }.missing, [])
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
