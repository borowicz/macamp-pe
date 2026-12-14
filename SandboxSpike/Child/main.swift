import Foundation
import Darwin

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: SandboxProbeChild <file-path>\n", stderr)
    exit(64)
}

let fileURL = URL(fileURLWithPath: CommandLine.arguments[1])

do {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    let byte = try handle.read(upToCount: 1) ?? Data()
    print("READ_OK bytes=\(byte.count)")
    exit(0)
} catch {
    fputs("READ_DENIED \(error)\n", stderr)
    exit(1)
}
