#if os(Linux)
import Glibc

// What AgentLink.swift uses of Darwin's sockets, by the same names.

let SOCK_STREAM = Int32(Glibc.SOCK_STREAM.rawValue)
let SHUT_RDWR = Int32(Glibc.SHUT_RDWR)

enum Darwin {
    static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { Glibc.read(fd, buffer, count) }
    static func write(_ fd: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int { Glibc.write(fd, buffer, count) }
}

/// Who is at the other end of a socket, as the kernel knows it.
func getpeereid(_ fd: Int32, _ uid: inout uid_t, _ gid: inout gid_t) -> Int32 {
    var peer = (pid: pid_t(0), uid: uid_t.max, gid: gid_t.max)
    var size = socklen_t(MemoryLayout.size(ofValue: peer))
    // 17 is SO_PEERCRED; its struct ucred is only declared for GNU sources.
    guard getsockopt(fd, SOL_SOCKET, 17, &peer, &size) == 0 else { return -1 }
    (uid, gid) = (peer.uid, peer.gid)
    return 0
}
#endif
