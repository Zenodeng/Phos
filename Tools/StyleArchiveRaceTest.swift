import Foundation
@testable import InteractionKit

@main
struct StyleArchiveRaceTest {
    static func main() throws {
        let a = CommandLine.arguments
        let root = URL(fileURLWithPath: a[1], isDirectory: true)
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let area = home.deletingLastPathComponent()
        guard area.lastPathComponent.hasPrefix("Phos524."),
              root.resolvingSymlinksInPath().deletingLastPathComponent() == area.appendingPathComponent("races", isDirectory: true)
        else { throw CocoaError(.fileWriteNoPermission) }
        let profileID = UUID(uuidString: a[2])!
        let observed = try StyleProfileStore.snapshot(profileID, in: root)
        let prepared: StyleProfileStore.Prepared?
        if a[3] == "delete" {
            prepared = nil
        } else {
            let sampleID = UUID(uuidString: a[3])!
            var proposed = observed.profile
            let sample = try StyleProfileStore.snapshot(sampleID, in: root)
            proposed.exemplars.append(sample.profile.exemplars[0])
            prepared = try StyleProfileStore.Prepared(StyleProfileStore.encode(proposed), id: profileID)
        }
        print("READY \(observed.profile.exemplars.count)")
        fflush(stdout)
        guard readLine() == "commit" else { exit(2) }
        do {
            try StyleProfileStore.publish(id: profileID, prepared: prepared, replacing: observed, in: root)
            print("COMMITTED")
        } catch StyleProfileStore.Failure.changed { print("CHANGED") }
        catch StyleProfileStore.Failure.busy { print("BUSY") }
        catch {
            let history = root.appendingPathComponent("History")
            if (try? Data(contentsOf: history)) == Data("blocked history directory".utf8),
               (error as NSError).domain == NSCocoaErrorDomain { print("BACKUP_UNAVAILABLE") }
            else { throw error }
        }
    }
}
