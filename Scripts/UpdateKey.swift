// Sparkle accepts a Base64-encoded, 32-byte Ed25519 seed on stdin. Only
// the corresponding public key is ever printed by this tool.
import CryptoKit
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
}

let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".liquid-engine-release")
let key = directory.appendingPathComponent("ed25519.key")
let create = CommandLine.arguments.dropFirst() == ["--create"]
guard create || CommandLine.arguments.dropFirst() == ["--public"] else {
    fail("Usage: swift Scripts/UpdateKey.swift --create | --public")
}
umask(0o077)
if create && mkdir(directory.path, 0o700) != 0 && errno != EEXIST {
    fail("Could not create the release key directory.")
}
var info = stat()
guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
      info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
    fail("Missing or unsafe ~/.liquid-engine-release. Expected a private directory with permissions 0700.")
}
if create {
    let fd = open(key.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    if fd >= 0 {
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let seed = Curve25519.Signing.PrivateKey().rawRepresentation
            try output.write(contentsOf: seed.base64EncodedData())
            try output.synchronize()
            try output.close()
        } catch { fail("Could not save the release key.") }
    } else if errno != EEXIST {
        fail("Could not create the release key.")
    }
}
let fd = open(key.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
      info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size == 44 else {
    fail("Missing or unsafe ~/.liquid-engine-release/ed25519.key. Expected the original key with permissions 0600.")
}
let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
guard let encoded = try? input.readToEnd(), let seed = Data(base64Encoded: encoded),
      let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
    fail("Invalid release key.")
}
print(signingKey.publicKey.rawRepresentation.base64EncodedString())
