import Foundation
// No fallback to unlink if the volume does not support Trash.
@main
struct TrashFile {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 7 else { exit(2) }
        var info = stat()
        guard lstat(args[1], &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { exit(3) }
        func ns(_ t: timespec) -> Int { t.tv_sec * 1_000_000_000 + t.tv_nsec }
        let actual = [String(UInt32(bitPattern: info.st_dev)), String(info.st_ino), String(info.st_size),
                      String(ns(info.st_mtimespec)), String(ns(info.st_ctimespec))]
        guard actual == Array(args.dropFirst(2)) else { exit(3) }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: args[1]), resultingItemURL: nil)
        } catch {
            exit(1)
        }
    }
}
