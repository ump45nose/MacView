import Darwin
import Foundation
import MVFoundation
import MVIO

/// 路径所在的挂载。
struct MountInfo: Sendable, Equatable {
    var mountPoint: String
    var fileSystem: String
    /// 挂载来源，例如 `//user@nas.example/Photos`、`nas.example:/export`。
    var source: String

    static func of(_ path: String) throws(SystemCallError) -> MountInfo {
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw .last("statfs") }
        return MountInfo(
            mountPoint: cString(of: &info.f_mntonname),
            fileSystem: cString(of: &info.f_fstypename),
            source: cString(of: &info.f_mntfromname)
        )
    }

    /// 网络卷的服务器地址；本地卷为 nil。
    var host: String? {
        guard case let .network(_, host, _) = Location.Root.network(fileSystem: fileSystem, source: source) else {
            return nil
        }
        return host
    }

    /// 路径相对挂载点的部分，用 `/` 分隔，挂载点本身为空串。
    func relativePath(of path: String) throws -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard resolved == mountPoint || resolved.hasPrefix(mountPoint + "/") else {
            throw ValidationFailure("\(path) 不在挂载点 \(mountPoint) 下")
        }
        return String(resolved.dropFirst(mountPoint.count).drop { $0 == "/" })
    }
}

/// smbfs 的挂载来源 `//[domain;][user@]server/share`（复用 Core 解析，另提取供 NetFS 挂载使用的用户名）。
struct SMBShare: Sendable, Equatable {
    var server: String
    var share: String
    var user: String?

    static func parse(source: String) -> SMBShare? {
        guard case let .network(_, host, share) = Location.Root.network(fileSystem: "smbfs", source: source) else {
            return nil
        }
        let authority = source.dropFirst(2).prefix { $0 != "/" }
        let user = authority.lastIndex(of: "@").flatMap { String(authority[..<$0]).removingPercentEncoding }
        return SMBShare(server: host, share: share, user: user)
    }
}

/// NFS 的挂载来源 `server:/export`（复用 Core 解析）。
struct NFSExport: Sendable, Equatable {
    var server: String
    var path: String

    static func parse(source: String) -> NFSExport? {
        guard case let .network(_, host, share) = Location.Root.network(fileSystem: "nfs", source: source),
              let colon = source.firstIndex(of: ":"),
              source[source.index(after: colon)...].hasPrefix("/")
        else { return nil }
        return NFSExport(server: host, path: "/" + share)
    }
}

/// 参数或环境不满足测量条件。
struct ValidationFailure: Error, CustomStringConvertible {
    var description: String

    init(_ description: String) {
        self.description = description
    }
}
