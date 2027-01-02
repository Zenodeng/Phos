import Foundation
@testable import InteractionKit

// Reads a local fixture manifest only. No dataset files are bundled.
// Both difficult negatives and genuine positives are mandatory.
@main struct StylePairMatrixTest {
    struct Pair: Codable { let original: String; let target: String; let kind: String }
    struct Record: Codable {
        let pair: Pair
        let outcome: String
        let preconfirmed: Bool
    }
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let results = URL(fileURLWithPath: CommandLine.arguments[2])
        let pairs = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        precondition(pairs.count == 866)
        precondition(pairs.allSatisfy { pair in
            [pair.original, pair.target].allSatisfy { !$0.contains("/") && !$0.isEmpty && $0 != "." && $0 != ".." }
        })
        var records = [Record]()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for pair in pairs.sorted(by: { $0.kind < $1.kind }) {
            try autoreleasepool {
                let a = root.appendingPathComponent(pair.original)
                let b = root.appendingPathComponent(pair.target)
                let key = UUID()
                let input = StylePairEstimator.Input(original: a, originalStamp: PhotoSourceStamp.capture(a)!,
                    reference: b, referenceStamp: PhotoSourceStamp.capture(b)!, photoID: key, copyID: nil, base: EditParams())
                var session = StylePairSession(original: a, photoID: key, reference: b)
                var status = "preview"
                do {
                    session.estimate = try StylePairEstimator.estimate(input)
                    precondition(session.estimate!.after < session.estimate!.before)
                } catch let error as StylePairEstimator.Failure {
                    status = String(describing: error)
                }
                precondition(input.unchanged && !session.confirmed)
                records.append(Record(pair: pair, outcome: status, preconfirmed: session.confirmed))
            }
            if records.count % 50 == 0 {
                try encoder.encode(records).write(to: results, options: .atomic)
                print("checked", records.count, "/", pairs.count, pair.kind)
                fflush(stdout)
            }
        }
        try encoder.encode(records).write(to: results, options: .atomic)
        for (kind,n) in ["cross":240,"near":160,"burst":2,"reverse":2,"valid":456,"raw":6].sorted(by: { $0.key < $1.key }) {
            let cat = records.filter { $0.pair.kind == kind }
            let accepted = cat.filter { $0.outcome == "preview" }.count
            print("R06",kind,cat.count,"previews",accepted,"verified without consent",cat.filter(\.preconfirmed).count)
            fflush(stdout)
            precondition(cat.count == n && cat.allSatisfy { !$0.preconfirmed })
            if kind == "raw" { precondition(accepted == n) }
            if kind == "valid" { precondition(accepted == n) }
            if kind == "cross" || kind == "near" { precondition(cat.allSatisfy { $0.outcome == "mismatch" }) }
            if kind == "burst" { precondition(cat.allSatisfy { $0.outcome == "captureConflict" }) }
            if kind == "reverse" { precondition(cat.allSatisfy { $0.outcome == "reversed" }) }
            if kind == "cross" || kind == "near" || kind == "burst" || kind == "reverse" { precondition(accepted == 0) }
        }
        print("PASS R06 positive and negative pair matrix")
    }
}
