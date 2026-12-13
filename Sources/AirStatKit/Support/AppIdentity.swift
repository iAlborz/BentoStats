import Foundation

/// Which app a process belongs to, from where its executable lives.
public enum AppIdentity {
    /// The enclosing app bundle: "/Applications/Claude.app/Contents/Frameworks/Claude"
    /// → "/Applications/Claude.app".
    ///
    /// A running process's executable is almost never the bundle itself — it lives
    /// several directories inside one — so testing the path for a ".app" suffix
    /// resolves nothing on a real machine. Taking the first ".app" component also gets
    /// helpers right: Safari's XPC services correctly resolve to Safari.
    public static func bundlePath(forExecutable path: String) -> String? {
        guard let range = path.range(of: ".app/") else {
            return path.hasSuffix(".app") ? path : nil
        }
        return String(path[path.startIndex..<range.lowerBound]) + ".app"
    }

    /// What a process is filed under when processes are added up by app: its app's name
    /// and bundle, so a browser's twenty helpers count as the browser, or for a process
    /// outside any app its own name and executable.
    public static func owner(ofExecutable path: String?, processName: String) -> (name: String, path: String?) {
        guard let path else { return (processName, nil) }
        if let bundle = bundlePath(forExecutable: path) {
            return (((bundle as NSString).lastPathComponent as NSString).deletingPathExtension, bundle)
        }
        let executable = (path as NSString).lastPathComponent
        if let plain = plainName(executable) { return (plain, nil) }
        return (executable.isEmpty ? processName : executable, path)
    }

    /// What a few of the Mac's own background processes are for, in place of names that
    /// say nothing to someone who has not met them: these are the ones that turn up at
    /// the top of a list of who is using the network or the disk.
    private static func plainName(_ executable: String) -> String? {
        switch executable {
        case "nsurlsessiond": return String(localized: "Background transfers")
        case "com.apple.WebKit.Networking": return String(localized: "Web pages")
        case "softwareupdated": return String(localized: "Software Update")
        case "cloudd": return "iCloud"
        case "bird": return "iCloud Drive"
        case "mds", "mds_stores", "mdworker", "mdworker_shared": return "Spotlight"
        case "backupd": return "Time Machine"
        default: return nil
        }
    }

    /// The same for a running process. Nil once it has gone.
    public static func owner(of pid: pid_t) -> (name: String, path: String?)? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return owner(ofExecutable: String(cString: buffer), processName: "")
        }
        // No path, as for another user's process: the name alone, which is open to anyone.
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return (String(cString: buffer), nil)
    }
}
