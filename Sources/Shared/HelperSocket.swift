import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Unix-domain socket helpers. One request line, one response, then close.
public enum UnixSocket {
    static func makeAddress(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        #if os(macOS)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let n = min(bytes.count, buf.count - 1)
            for i in 0..<n { buf[i] = bytes[i] }
            buf[n] = 0
        }
        return addr
    }

    static func setNoSigPipe(_ fd: Int32) {
        #if os(macOS)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            while sent < data.count {
                let n = write(fd, base + sent, data.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// Reads until newline or EOF (max 1 MB).
    static func readLine(_ fd: Int32) -> Data {
        var result = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while result.count < 1_000_000 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            result.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(10) { break }
        }
        if let nl = result.firstIndex(of: 10) { result = result.prefix(upTo: nl) }
        return result
    }

    /// Client: send a request, wait for the response.
    public static func send<Req: Encodable, Resp: Decodable>(_ request: Req, to path: String, as: Resp.Type, timeout: Int = 5) throws -> Resp {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.failed("socket() failed") }
        defer { close(fd) }
        setNoSigPipe(fd)
        setTimeout(fd, seconds: timeout)
        var addr = makeAddress(path)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw SocketError.notRunning }
        var data = try JSONEncoder().encode(request)
        data.append(10)
        guard writeAll(fd, data) else { throw SocketError.failed("write failed") }
        let reply = readLine(fd)
        guard !reply.isEmpty else { throw SocketError.failed("no reply from helper") }
        return try JSONDecoder().decode(Resp.self, from: reply)
    }

    /// Server: bind and listen. Returns the listening fd.
    public static func listen(at path: String, mode: mode_t) throws -> Int32 {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.failed("socket() failed") }
        var addr = makeAddress(path)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { close(fd); throw SocketError.failed("bind() failed: \(errno)") }
        chmod(path, mode)
        #if canImport(Darwin)
        let listened = Darwin.listen(fd, 8)
        #else
        let listened = Glibc.listen(fd, 8)
        #endif
        guard listened == 0 else { close(fd); throw SocketError.failed("listen() failed") }
        return fd
    }

    /// Server: accept connections forever, calling `handle` with each request line.
    public static func serve(fd: Int32, handle: @escaping (Data) -> Data) -> Never {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            setNoSigPipe(client)
            setTimeout(client, seconds: 5)
            let request = readLine(client)
            var reply = handle(request)
            reply.append(10)
            _ = writeAll(client, reply)
            close(client)
        }
    }
}

public enum SocketError: LocalizedError {
    case notRunning
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning: return "The Little Tools helper isn't running. Install it from the Battery or Fans page."
        case .failed(let s): return s
        }
    }
}
