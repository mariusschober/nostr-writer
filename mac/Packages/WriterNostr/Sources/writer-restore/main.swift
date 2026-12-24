import Foundation
import WriterNostr

// swift run writer-restore <code> <relay> … <folder>
let words = Array(CommandLine.arguments.dropFirst())
guard words.count >= 3 else {
    print("writer-restore <code from the recovery sheet> <relay> [more relays] <folder>\nBrings every text back into the folder. NSEC=… in the environment logs in with that key where a relay asks for it.")
    exit(2)
}
do {
    let key = try LibraryKey(code: words[0]), folder = URL(fileURLWithPath: words.last!), name = try ProcessInfo.processInfo.environment["NSEC"].map(NostrSecretKey.parse)
    var login: NameLogin?
    if let name { login = { LibraryConnections.login(name, $0, $1) } }
    let connections = LibraryConnections(key: key, name: login)
    let relays = words[1..<(words.count - 1)].map { SyncRelay(address: (try? RelaySettings.normalized($0)) ?? $0, login: name == nil ? .library : .both) }
    let found = await LibraryRestore.look(relays, connections)
    for (relay, problem) in found.problems.sorted(by: { $0.key < $1.key }) { print("\(relay): \(problem)") }
    let count = try LibraryRestore.write(found, into: folder)
    print("\(count) texts are in \(folder.path).\(found.damaged > 0 ? " \(found.damaged) things could not be read." : "")")
    exit(count > 0 || found.problems.isEmpty ? 0 : 1)
} catch { print(error.localizedDescription); exit(1) }
