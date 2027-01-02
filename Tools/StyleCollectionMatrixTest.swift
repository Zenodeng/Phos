import Foundation
@testable import InteractionKit

/// This test renames both roles differently, in a different order, before
/// calling the production scanner. No label/filename enters the matcher.
@main struct StyleCollectionMatrixTest {
    struct Pair: Codable { let original, target, kind: String }
    struct Record: Codable {
        let run: String, export: String, expected: String, top: String?
        let clear: Bool, selected: Bool, light: Float?, edges: Float?
    }
    static func main() throws {
        let fm = FileManager.default
        let samples = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let out = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let left = out.appendingPathComponent("in"), right = out.appendingPathComponent("out")
        for dir in [left, right] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let data = try Data(contentsOf: samples.appendingPathComponent("manifest.json"))
        let pairs = try JSONDecoder().decode([Pair].self, from: data).filter { $0.kind == "valid" }
        precondition(pairs.count == 456)
        var sources = [URL](), exports = [URL](), records = [Record]()
        var expected = [URL: URL]()
        for (n, pair) in pairs.enumerated() {
            let a = left.appendingPathComponent("src-\((n * 179 + 203) % pairs.count).jpg")
            let b = right.appendingPathComponent("print-\((n * 221 + 11) % pairs.count).jpg")
            try fm.copyItem(at: samples.appendingPathComponent(pair.original), to: a)
            try fm.copyItem(at: samples.appendingPathComponent(pair.target), to: b)
            sources.append(a)
            exports.append(b)
            expected[b] = a
        }
        let profileDir = out.appendingPathComponent("untouched")
        let request = StyleCollection.Input(exports: [right], originals: [left], mode: .pairs,
                                            directory: profileDir, name: "matrix")
        func check(_ run: String, _ n: Int) throws {
            let begin = Date()
            let review = try StyleCollection.scan(request)
            let batch = review.rows.map { row in
                Record(run: run, export: row.file.name, expected: expected[row.file.url]!.lastPathComponent,
                       top: row.original?.asset.name, clear: row.suggested?.clear == true, selected: row.included,
                       light: row.suggested?.similarity.light, edges: row.suggested?.similarity.edges)
            }
            let clear = batch.filter(\.clear)
            let correct = clear.filter { $0.expected == $0.top }.count
            let top = batch.filter { $0.expected == $0.top }.count
            print("candidates", run, review.sources.count, batch.count, "invalid", review.rejected.count,
                  "correct top", top, "distinct", clear.count, "correct distinct", correct,
                  "confirmed", review.selectedCount, "seconds", Date().timeIntervalSince(begin))
            fflush(stdout)
            records += batch
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(records).write(to: out.appendingPathComponent("candidates.json"), options: .atomic)
            precondition(batch.count == n && review.sources.count == 456 && review.rejected.isEmpty)
            precondition(batch.allSatisfy { !$0.selected } && review.draft == nil && !review.canPrepare)
            precondition(correct == clear.count && correct * 100 >= 95 * n)
            precondition(!fm.fileExists(atPath: profileDir.path))
        }
        try check("full", 456)
        for i in stride(from: 0, to: 456, by: 5) { try fm.removeItem(at: exports[i]) }
        try check("missing", 364)
        for n in ["6735.ARW", "6736.ARW"] {
            let original = samples.appendingPathComponent(n)
            let other = (n == "6735.ARW" ? "6736.ARW" : "6735.ARW") + "-finished.jpg"
            let check = try StyleCollection.scan(.init(exports: [samples.appendingPathComponent(other)],
                originals: [original], mode: .pairs, directory: profileDir, name: "burst"))
            precondition(check.rows.count == 1 && check.sources.count == 1 && check.selectedCount == 0)
            precondition(check.rows.first?.original == nil && !check.canPrepare)
        }
        print("PASS M02 renamed candidates, missing exports, absent burst partner and zero confirmations")
    }
}
