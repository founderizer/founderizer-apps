import Testing
@testable import FleetCore

/// **No part of a target reaches `ssh` as one of its options** (`SSHCall.arguments`): `--` ends the options before the
/// destination in each shape and with each key, so a user such as `-oProxyCommand=<command>`, which `ssh` would run on
/// this Mac as a local command, is only a user name there.
struct SSHCallTests {
    @Test func theDestinationStandsAfterTheEndOfTheOptionsInEveryShapeAndMode() {
        let keys: [SSHCall.Key] = [.owner, .file("/Users/me/.ssh/founderizer_ed25519"),
                                   .agent(publicKey: "/Users/me/.ssh/founderizer_ed25519.pub", socket: "/tmp/fz-agent")]
        for key in keys {
            let command = SSHCall(host: "203.0.113.5", user: "-oProxyCommand=id", port: 22, identityFile: "/Users/me/.ssh/id_vps",
                                  options: ["-o", "BatchMode=yes"], shape: .command("true")).arguments(key)
            #expect(Array(command.suffix(3)) == ["--", "-oProxyCommand=id@203.0.113.5", "true"], "\(key)")
            #expect(command.filter { $0 == "--" }.count == 1, "\(key)")
            let master = SSHCall(host: "203.0.113.5", user: "-oProxyCommand=id", port: 22, options: ["-o", "BatchMode=yes"],
                                 shape: .master(controlPath: "/tmp/fz-control")).arguments(key)
            // The user is the value of `-l`, which `ssh` never reads as an option of its own.
            #expect(Array(master.suffix(4)) == ["-l", "-oProxyCommand=id", "--", "203.0.113.5"], "\(key)")
            #expect(master.filter { $0 == "--" }.count == 1, "\(key)")
        }
    }
}
