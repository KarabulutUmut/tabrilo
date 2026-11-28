// Fixture-only seed exchange with Sparkle's sign_update 32-byte input format.
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 2 else { exit(2) }
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: directory.appendingPathComponent("test-seed"), options: .withoutOverwriting)
try key.publicKey.rawRepresentation.base64EncodedData().write(to: directory.appendingPathComponent("public"), options: .withoutOverwriting)
